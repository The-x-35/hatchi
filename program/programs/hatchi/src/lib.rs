//! Hatchi — an on-chain Tamagotchi whose live state runs on a MagicBlock
//! Ephemeral Rollup, with VRF-decided hatching, traits, and rare mutations.
//!
//! Lifecycle:
//!   initialize_pet + delegate_pet   (base layer, wallet-signed)
//!   create_session                  (ER, wallet-signed once)
//!   request_hatch → callback_hatch  (ER, VRF request → oracle callback)
//!   feed / play / rest              (ER, session-key signed, gasless)
//!   request_evolve → callback_evolve(ER, VRF-gated rare-mutation roll)
//!   transfer_pet                    (wallet-signed; clears session)
//!   commit_pet / undelegate_pet     (settle ER state to base layer)
//!
//! Session keys are implemented in-account: the wallet authorizes an
//! ephemeral device keypair (`session_key`) with an expiry, and the
//! tap-heavy actions accept owner OR unexpired session key. The session
//! key pays the (zero) ER fee, so taps never touch the wallet.
//!
//! No permadeath: neglect makes a Hatchi sad/sleepy, never gone.

use anchor_lang::prelude::*;
use ephemeral_rollups_sdk::anchor::{commit, delegate, ephemeral, vrf, vrf_callback};
use ephemeral_rollups_sdk::cpi::DelegateConfig;
use ephemeral_rollups_sdk::ephem::MagicIntentBundleBuilder;
use ephemeral_rollups_sdk::vrf::{
    self as vrf_sdk,
    instructions::{create_request_scoped_randomness_ix, RequestRandomnessParams},
    types::SerializableAccountMeta,
};

declare_id!("5Lf291dTqbVbyUkBdEEhSha5fjNTUoGUd9c9k6L3Qm8s");

pub const PET_SEED: &[u8] = b"pet";

pub const STAGE_EGG: u8 = 0;
pub const STAGE_HATCHLING: u8 = 1;
pub const STAGE_JUVENILE: u8 = 2;
pub const STAGE_ADULT: u8 = 3;

pub const STAT_MAX: u8 = 100;

// Care effects (clamped to [0, 100]).
pub const FEED_HUNGER_GAIN: u8 = 25;
pub const FEED_ENERGY_GAIN: u8 = 5;
pub const PLAY_HAPPINESS_GAIN: u8 = 25;
pub const PLAY_ENERGY_COST: u8 = 10;
pub const PLAY_HUNGER_COST: u8 = 5;
pub const REST_ENERGY_GAIN: u8 = 30;
pub const REST_HAPPINESS_GAIN: u8 = 5;

// Deterministic decay per minute since last_action_ts.
pub const DECAY_HUNGER_PER_MIN: u64 = 2;
pub const DECAY_HAPPINESS_PER_MIN: u64 = 2;
pub const DECAY_ENERGY_PER_MIN: u64 = 1;

// Evolution gates — demo-friendly real-time thresholds.
pub const EVOLVE_MIN_STAGE_SECONDS: i64 = 90;
pub const EVOLVE_MIN_AVG_STATS: u16 = 40;
// Rare mutation chance on each evolution, percent.
pub const MUTATION_CHANCE_PCT: u8 = 15;

pub const SPECIES_COUNT: u8 = 3;

#[ephemeral]
#[program]
pub mod hatchi {
    use super::*;

    /// Create the pet PDA. `owner` need not sign — the payer covers rent, so
    /// a pet can be initialized for any wallet (the app passes the MWA wallet).
    pub fn initialize_pet(ctx: Context<InitializePet>, owner: Pubkey) -> Result<()> {
        let pet = &mut ctx.accounts.pet;
        let now = Clock::get()?.unix_timestamp;
        pet.owner = owner;
        pet.session_key = Pubkey::default();
        pet.session_expiry = 0;
        pet.created_ts = now;
        pet.birth_ts = 0;
        pet.stage_started_ts = now;
        pet.last_action_ts = now;
        pet.stage = STAGE_EGG;
        pet.species = 0;
        pet.rarity = 0;
        pet.traits = [0; 6];
        pet.mutation = 0;
        pet.hunger = 70;
        pet.happiness = 70;
        pet.energy = 70;
        pet.vrf_pending = false;
        pet.bump = ctx.bumps.pet;
        Ok(())
    }

    /// Delegate the pet PDA to the Ephemeral Rollup. Optionally pass the ER
    /// validator pubkey as the first remaining account to pin a region.
    pub fn delegate_pet(ctx: Context<DelegatePet>, owner: Pubkey) -> Result<()> {
        ctx.accounts.delegate_pet(
            &ctx.accounts.payer,
            &[PET_SEED, owner.as_ref()],
            DelegateConfig {
                validator: ctx.remaining_accounts.first().map(|acc| acc.key()),
                ..Default::default()
            },
        )?;
        Ok(())
    }

    /// Authorize an ephemeral device keypair to drive feed/play/rest until
    /// `expiry_ts`. Wallet-signed (runs on the ER once the pet is delegated).
    pub fn create_session(
        ctx: Context<OwnerAction>,
        session_key: Pubkey,
        expiry_ts: i64,
    ) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        require!(expiry_ts > now, HatchiError::SessionExpiryInPast);
        let pet = &mut ctx.accounts.pet;
        pet.session_key = session_key;
        pet.session_expiry = expiry_ts;
        Ok(())
    }

    /// Revoke the active session key. Wallet-signed.
    pub fn revoke_session(ctx: Context<OwnerAction>) -> Result<()> {
        let pet = &mut ctx.accounts.pet;
        pet.session_key = Pubkey::default();
        pet.session_expiry = 0;
        Ok(())
    }

    /// Feed — runs on the ER, owner- or session-signed, gasless.
    pub fn feed(ctx: Context<PetAction>) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        pet.assert_authority(&ctx.accounts.authority.key(), now)?;
        pet.require_hatched()?;
        pet.apply_decay(now);
        pet.hunger = clamp_add(pet.hunger, FEED_HUNGER_GAIN);
        pet.energy = clamp_add(pet.energy, FEED_ENERGY_GAIN);
        pet.last_action_ts = now;
        Ok(())
    }

    /// Play — runs on the ER, owner- or session-signed, gasless.
    pub fn play(ctx: Context<PetAction>) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        pet.assert_authority(&ctx.accounts.authority.key(), now)?;
        pet.require_hatched()?;
        pet.apply_decay(now);
        pet.happiness = clamp_add(pet.happiness, PLAY_HAPPINESS_GAIN);
        pet.energy = pet.energy.saturating_sub(PLAY_ENERGY_COST);
        pet.hunger = pet.hunger.saturating_sub(PLAY_HUNGER_COST);
        pet.last_action_ts = now;
        Ok(())
    }

    /// Rest — runs on the ER, owner- or session-signed, gasless.
    pub fn rest(ctx: Context<PetAction>) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        pet.assert_authority(&ctx.accounts.authority.key(), now)?;
        pet.require_hatched()?;
        pet.apply_decay(now);
        pet.energy = clamp_add(pet.energy, REST_ENERGY_GAIN);
        pet.happiness = clamp_add(pet.happiness, REST_HAPPINESS_GAIN);
        pet.last_action_ts = now;
        Ok(())
    }

    /// Request the VRF hatch roll. Owner- or session-signed: the wallet
    /// authorizes the session key at mint (base layer), so the tap-to-hatch
    /// runs on the ER with no wallet prompt (wallets can't simulate ER
    /// blockhashes and stall on such sign requests).
    pub fn request_hatch(ctx: Context<RequestRoll>, client_seed: u8) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        {
            let pet = &mut ctx.accounts.pet;
            pet.assert_authority(&ctx.accounts.payer.key(), now)?;
            require!(pet.stage == STAGE_EGG, HatchiError::AlreadyHatched);
            require!(!pet.vrf_pending, HatchiError::RollAlreadyPending);
            pet.vrf_pending = true;
            pet.last_action_ts = now;
        }
        let ix = create_request_scoped_randomness_ix(RequestRandomnessParams {
            payer: ctx.accounts.payer.key(),
            oracle_queue: ctx.accounts.oracle_queue.key(),
            callback_program_id: ID,
            callback_discriminator: instruction::CallbackHatch::DISCRIMINATOR.to_vec(),
            caller_seed: [client_seed; 32],
            accounts_metas: Some(vec![SerializableAccountMeta {
                pubkey: ctx.accounts.pet.key(),
                is_signer: false,
                is_writable: true,
            }]),
            ..Default::default()
        });
        ctx.accounts
            .invoke_signed_vrf(&ctx.accounts.payer.to_account_info(), &ix)?;
        Ok(())
    }

    /// VRF oracle callback: assign species, traits, and rarity — the birth.
    pub fn callback_hatch(ctx: Context<VrfCallback>, randomness: [u8; 32]) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        require!(pet.stage == STAGE_EGG, HatchiError::AlreadyHatched);
        pet.species = vrf_sdk::rnd::random_u8_with_range(&randomness, 0, SPECIES_COUNT - 1);
        pet.rarity = roll_rarity(vrf_sdk::rnd::random_u8_with_range(&randomness, 0, 99));
        // Trait bytes: color, pattern, eyes, mouth, ears, accessory.
        pet.traits.copy_from_slice(&randomness[2..8]);
        pet.stage = STAGE_HATCHLING;
        pet.birth_ts = now;
        pet.stage_started_ts = now;
        pet.last_action_ts = now;
        pet.hunger = 80;
        pet.happiness = 80;
        pet.energy = 80;
        pet.vrf_pending = false;
        emit!(HatchEvent {
            pet: pet.key(),
            owner: pet.owner,
            species: pet.species,
            rarity: pet.rarity,
            traits: pet.traits,
            randomness,
        });
        Ok(())
    }

    /// Request the evolution roll. Checks age + care gates, then asks VRF for
    /// the rare-mutation roll. Owner- or session-signed, on the ER.
    pub fn request_evolve(ctx: Context<RequestRoll>, client_seed: u8) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        {
            let pet = &mut ctx.accounts.pet;
            pet.assert_authority(&ctx.accounts.payer.key(), now)?;
            pet.require_hatched()?;
            require!(pet.stage < STAGE_ADULT, HatchiError::FullyGrown);
            require!(!pet.vrf_pending, HatchiError::RollAlreadyPending);
            pet.apply_decay(now);
            require!(
                now.saturating_sub(pet.stage_started_ts) >= EVOLVE_MIN_STAGE_SECONDS,
                HatchiError::TooYoungToEvolve
            );
            let avg =
                (pet.hunger as u16 + pet.happiness as u16 + pet.energy as u16) / 3;
            require!(avg >= EVOLVE_MIN_AVG_STATS, HatchiError::NeedsMoreCare);
            pet.vrf_pending = true;
            pet.last_action_ts = now;
        }
        let ix = create_request_scoped_randomness_ix(RequestRandomnessParams {
            payer: ctx.accounts.payer.key(),
            oracle_queue: ctx.accounts.oracle_queue.key(),
            callback_program_id: ID,
            callback_discriminator: instruction::CallbackEvolve::DISCRIMINATOR.to_vec(),
            caller_seed: [client_seed; 32],
            accounts_metas: Some(vec![SerializableAccountMeta {
                pubkey: ctx.accounts.pet.key(),
                is_signer: false,
                is_writable: true,
            }]),
            ..Default::default()
        });
        ctx.accounts
            .invoke_signed_vrf(&ctx.accounts.payer.to_account_info(), &ix)?;
        Ok(())
    }

    /// VRF oracle callback: advance the stage; the roll decides whether a
    /// rare mutation flourish is applied (idempotent via vrf_pending/stage).
    pub fn callback_evolve(ctx: Context<VrfCallback>, randomness: [u8; 32]) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        require!(pet.vrf_pending, HatchiError::NoRollPending);
        require!(
            pet.stage >= STAGE_HATCHLING && pet.stage < STAGE_ADULT,
            HatchiError::FullyGrown
        );
        pet.stage += 1;
        let roll = vrf_sdk::rnd::random_u8_with_range(&randomness, 0, 99);
        let mutated = roll < MUTATION_CHANCE_PCT;
        if mutated && pet.mutation == 0 {
            // Variant 1..=3 keyed off the roll — distinct visual flourish.
            pet.mutation = 1 + (randomness[9] % 3);
        }
        pet.stage_started_ts = now;
        pet.last_action_ts = now;
        pet.vrf_pending = false;
        emit!(EvolveEvent {
            pet: pet.key(),
            owner: pet.owner,
            stage: pet.stage,
            mutated,
            mutation: pet.mutation,
            randomness,
        });
        Ok(())
    }

    /// Reassign ownership — proves the pet is a real, tradeable asset.
    /// Wallet-signed; clears any active session key.
    pub fn transfer_pet(ctx: Context<OwnerAction>, new_owner: Pubkey) -> Result<()> {
        let pet = &mut ctx.accounts.pet;
        require!(!pet.vrf_pending, HatchiError::RollAlreadyPending);
        pet.owner = new_owner;
        pet.session_key = Pubkey::default();
        pet.session_expiry = 0;
        pet.last_action_ts = Clock::get()?.unix_timestamp;
        Ok(())
    }

    /// Commit current ER state to base layer without undelegating.
    pub fn commit_pet(ctx: Context<CommitPet>) -> Result<()> {
        MagicIntentBundleBuilder::new(
            ctx.accounts.payer.to_account_info(),
            ctx.accounts.magic_context.to_account_info(),
            ctx.accounts.magic_program.to_account_info(),
        )
        .commit(&[ctx.accounts.pet.to_account_info()])
        .build_and_invoke()?;
        Ok(())
    }

    /// Commit and return the pet PDA to base-layer ownership.
    pub fn undelegate_pet(ctx: Context<CommitPet>) -> Result<()> {
        MagicIntentBundleBuilder::new(
            ctx.accounts.payer.to_account_info(),
            ctx.accounts.magic_context.to_account_info(),
            ctx.accounts.magic_program.to_account_info(),
        )
        .commit_and_undelegate(&[ctx.accounts.pet.to_account_info()])
        .build_and_invoke()?;
        Ok(())
    }
}

/// Map a uniform 0..=99 roll to a rarity tier.
/// 0=Common 60%, 1=Uncommon 25%, 2=Rare 10%, 3=Epic 4%, 4=Legendary 1%.
fn roll_rarity(roll: u8) -> u8 {
    match roll {
        0..=59 => 0,
        60..=84 => 1,
        85..=94 => 2,
        95..=98 => 3,
        _ => 4,
    }
}

fn clamp_add(value: u8, add: u8) -> u8 {
    value.saturating_add(add).min(STAT_MAX)
}

#[derive(Accounts)]
#[instruction(owner: Pubkey)]
pub struct InitializePet<'info> {
    #[account(mut)]
    pub payer: Signer<'info>,
    #[account(
        init,
        payer = payer,
        space = 8 + Pet::INIT_SPACE,
        seeds = [PET_SEED, owner.as_ref()],
        bump
    )]
    pub pet: Account<'info, Pet>,
    pub system_program: Program<'info, System>,
}

#[delegate]
#[derive(Accounts)]
#[instruction(owner: Pubkey)]
pub struct DelegatePet<'info> {
    #[account(mut)]
    pub payer: Signer<'info>,
    /// CHECK: pet PDA, validated by seeds; must be AccountInfo for the `del` constraint
    #[account(mut, del, seeds = [PET_SEED, owner.as_ref()], bump)]
    pub pet: AccountInfo<'info>,
}

/// Wallet-only instructions (create/revoke session, transfer). The pet is
/// addressed directly (no seeds re-derivation) so ownership can change while
/// the account address stays stable.
#[derive(Accounts)]
pub struct OwnerAction<'info> {
    pub owner: Signer<'info>,
    #[account(mut, has_one = owner @ HatchiError::NotPetOwner)]
    pub pet: Account<'info, Pet>,
}

/// Tap actions: owner OR unexpired session key (checked in the handler).
#[derive(Accounts)]
pub struct PetAction<'info> {
    pub authority: Signer<'info>,
    #[account(mut)]
    pub pet: Account<'info, Pet>,
}

#[vrf]
#[derive(Accounts)]
pub struct RequestRoll<'info> {
    #[account(mut)]
    pub payer: Signer<'info>,
    #[account(mut)]
    pub pet: Account<'info, Pet>,
    /// CHECK: VRF oracle queue — base-layer or delegated (ER) default queue.
    #[account(
        mut,
        constraint =
            oracle_queue.key() == vrf_sdk::consts::DEFAULT_QUEUE ||
            oracle_queue.key() == vrf_sdk::consts::DEFAULT_EPHEMERAL_QUEUE ||
            oracle_queue.key() == vrf_sdk::consts::DEFAULT_TEST_QUEUE ||
            oracle_queue.key() == vrf_sdk::consts::DEFAULT_EPHEMERAL_TEST_QUEUE
            @ HatchiError::InvalidOracleQueue
    )]
    pub oracle_queue: UncheckedAccount<'info>,
}

#[vrf_callback]
#[derive(Accounts)]
pub struct VrfCallback<'info> {
    #[account(mut)]
    pub pet: Account<'info, Pet>,
}

#[commit]
#[derive(Accounts)]
pub struct CommitPet<'info> {
    #[account(mut)]
    pub payer: Signer<'info>,
    #[account(mut)]
    pub pet: Account<'info, Pet>,
}

#[account]
#[derive(InitSpace)]
pub struct Pet {
    pub owner: Pubkey,
    /// Ephemeral device key authorized for feed/play/rest; default = none.
    pub session_key: Pubkey,
    pub session_expiry: i64,
    pub created_ts: i64,
    /// Set by the VRF hatch callback.
    pub birth_ts: i64,
    /// When the current evolution stage began.
    pub stage_started_ts: i64,
    pub last_action_ts: i64,
    pub stage: u8,
    pub species: u8,
    pub rarity: u8,
    /// color, pattern, eyes, mouth, ears, accessory — assigned by VRF.
    pub traits: [u8; 6],
    pub mutation: u8,
    pub hunger: u8,
    pub happiness: u8,
    pub energy: u8,
    pub vrf_pending: bool,
    pub bump: u8,
}

impl Pet {
    /// Owner or unexpired session key.
    fn assert_authority(&self, signer: &Pubkey, now: i64) -> Result<()> {
        if *signer == self.owner {
            return Ok(());
        }
        if self.session_key != Pubkey::default()
            && *signer == self.session_key
            && now < self.session_expiry
        {
            return Ok(());
        }
        err!(HatchiError::UnauthorizedSigner)
    }

    fn require_hatched(&self) -> Result<()> {
        require!(self.stage >= STAGE_HATCHLING, HatchiError::StillAnEgg);
        Ok(())
    }

    /// Deterministic stat decay from elapsed time. Never kills: stats floor
    /// at 0 and the Hatchi just looks sad/sleepy until cared for.
    fn apply_decay(&mut self, now: i64) {
        let elapsed_min = (now.saturating_sub(self.last_action_ts).max(0) as u64) / 60;
        if elapsed_min == 0 {
            return;
        }
        self.hunger = decayed(self.hunger, elapsed_min, DECAY_HUNGER_PER_MIN);
        self.happiness = decayed(self.happiness, elapsed_min, DECAY_HAPPINESS_PER_MIN);
        self.energy = decayed(self.energy, elapsed_min, DECAY_ENERGY_PER_MIN);
    }
}

fn decayed(stat: u8, minutes: u64, rate_per_min: u64) -> u8 {
    stat.saturating_sub(minutes.saturating_mul(rate_per_min).min(u8::MAX as u64) as u8)
}

#[event]
pub struct HatchEvent {
    pub pet: Pubkey,
    pub owner: Pubkey,
    pub species: u8,
    pub rarity: u8,
    pub traits: [u8; 6],
    pub randomness: [u8; 32],
}

#[event]
pub struct EvolveEvent {
    pub pet: Pubkey,
    pub owner: Pubkey,
    pub stage: u8,
    pub mutated: bool,
    pub mutation: u8,
    pub randomness: [u8; 32],
}

#[error_code]
pub enum HatchiError {
    #[msg("Signer is not the pet's owner")]
    NotPetOwner,
    #[msg("Signer is neither the owner nor a valid session key")]
    UnauthorizedSigner,
    #[msg("Session expiry must be in the future")]
    SessionExpiryInPast,
    #[msg("The egg hasn't hatched yet")]
    StillAnEgg,
    #[msg("This pet has already hatched")]
    AlreadyHatched,
    #[msg("A randomness roll is already pending")]
    RollAlreadyPending,
    #[msg("No randomness roll is pending")]
    NoRollPending,
    #[msg("This Hatchi is fully grown")]
    FullyGrown,
    #[msg("Not enough time in this stage to evolve yet")]
    TooYoungToEvolve,
    #[msg("This Hatchi needs more care before it can evolve")]
    NeedsMoreCare,
    #[msg("Unrecognized VRF oracle queue")]
    InvalidOracleQueue,
}
