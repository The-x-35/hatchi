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
use anchor_lang::solana_program::{
    instruction::{AccountMeta as SolAccountMeta, Instruction as SolInstruction},
    program::invoke,
};
use ephemeral_rollups_sdk::consts::MAGIC_PROGRAM_ID;
use magicblock_magic_program_api::{args::ScheduleTaskArgs, instruction::MagicBlockInstruction};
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

// Food economy — types rolled by VRF on claim (weighted).
pub const FOOD_TYPES: usize = 4; // 0 Berry, 1 Fish, 2 Cake, 3 Golden Tonic
pub const FOOD_CLAIM_COOLDOWN_SECS: i64 = 60;
pub const PANTRY_MAX_PER_TYPE: u8 = 9;
// Poop accrues every 2 minutes since last clean (capped in the client art).
pub const CLEAN_HAPPINESS_GAIN: u8 = 10;

// Autonomous life: while asleep the pet recharges this much per tick and
// wakes at the threshold. Ticks come from an ER crank — no servers.
pub const SLEEP_REGEN_PER_TICK: u8 = 6;
pub const WAKE_ENERGY: u8 = 60;
pub const PLAYDATE_HAPPINESS: u8 = 15;

#[ephemeral]
#[program]
pub mod hatchi {
    use super::*;

    /// Create the pet PDA. `owner` need not sign — the payer covers rent, so
    /// a pet can be initialized for any wallet (the app passes the MWA wallet).
    pub fn initialize_pet(ctx: Context<InitializePet>, owner: Pubkey) -> Result<()> {
        let pet = &mut ctx.accounts.pet;
        // init_if_needed heals zombie accounts (zeroed by a close that a
        // late ER commit resurrected). A live pet must never be re-initialized.
        require!(
            pet.owner == Pubkey::default(),
            HatchiError::PetAlreadyExists
        );
        let now = Clock::get()?.unix_timestamp;
        pet.owner = owner;
        pet.session_key = Pubkey::default();
        pet.session_expiry = 0;
        pet.created_ts = now;
        pet.birth_ts = 0;
        pet.stage_started_ts = now;
        pet.last_action_ts = now;
        pet.last_cleaned_ts = now;
        pet.last_food_claim_ts = 0;
        pet.pantry = [1, 0, 0, 0]; // one starter berry
        pet.care_count = 0;
        pet.name = [0; 16];
        pet.asleep = false;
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

    /// Feed a specific food from the on-chain pantry — runs on the ER.
    /// Effects per type: Berry (+15 hunger +5 happy), Fish (+25 hunger),
    /// Cake (+10 hunger +15 happy −5 energy), Golden Tonic (+30 all).
    pub fn feed(ctx: Context<PetAction>, food_type: u8) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        pet.assert_authority(&ctx.accounts.authority.key(), now)?;
        pet.require_hatched()?;
        let idx = food_type as usize;
        require!(idx < FOOD_TYPES, HatchiError::UnknownFood);
        require!(pet.pantry[idx] > 0, HatchiError::PantryEmpty);
        pet.pantry[idx] -= 1;
        pet.apply_decay(now);
        match food_type {
            0 => {
                pet.hunger = clamp_add(pet.hunger, 15);
                pet.happiness = clamp_add(pet.happiness, 5);
            }
            1 => pet.hunger = clamp_add(pet.hunger, 25),
            2 => {
                pet.hunger = clamp_add(pet.hunger, 10);
                pet.happiness = clamp_add(pet.happiness, 15);
                pet.energy = pet.energy.saturating_sub(5);
            }
            _ => {
                pet.hunger = clamp_add(pet.hunger, 30);
                pet.happiness = clamp_add(pet.happiness, 30);
                pet.energy = clamp_add(pet.energy, 30);
            }
        }
        pet.care_count = pet.care_count.saturating_add(1);
        pet.asleep = false;
        pet.last_action_ts = now;
        Ok(())
    }

    /// Scoop the poop — runs on the ER. Poop accrual is derived
    /// deterministically from last_cleaned_ts by clients.
    pub fn clean(ctx: Context<PetAction>) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        pet.assert_authority(&ctx.accounts.authority.key(), now)?;
        pet.require_hatched()?;
        pet.apply_decay(now);
        pet.happiness = clamp_add(pet.happiness, CLEAN_HAPPINESS_GAIN);
        pet.last_cleaned_ts = now;
        pet.care_count = pet.care_count.saturating_add(1);
        pet.last_action_ts = now;
        Ok(())
    }

    /// Name the Hatchi (UTF-8, zero-padded). Owner- or session-signed.
    pub fn set_name(ctx: Context<PetAction>, name: [u8; 16]) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        pet.assert_authority(&ctx.accounts.authority.key(), now)?;
        pet.name = name;
        Ok(())
    }

    /// Ask the VRF oracle what food falls from the sky. Session-signed on
    /// the ER; 60s cooldown. The callback stocks the pantry.
    pub fn request_food(ctx: Context<RequestRoll>, client_seed: u8) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        {
            let pet = &mut ctx.accounts.pet;
            pet.assert_authority(&ctx.accounts.payer.key(), now)?;
            pet.require_hatched()?;
            require!(!pet.vrf_pending, HatchiError::RollAlreadyPending);
            require!(
                now.saturating_sub(pet.last_food_claim_ts) >= FOOD_CLAIM_COOLDOWN_SECS,
                HatchiError::FoodClaimCooldown
            );
            pet.vrf_pending = true;
        }
        let ix = create_request_scoped_randomness_ix(RequestRandomnessParams {
            payer: ctx.accounts.payer.key(),
            oracle_queue: ctx.accounts.oracle_queue.key(),
            callback_program_id: ID,
            callback_discriminator: instruction::CallbackFood::DISCRIMINATOR.to_vec(),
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

    /// VRF callback: weighted food type (40/30/25/5) and quantity 1–2.
    pub fn callback_food(ctx: Context<VrfCallback>, randomness: [u8; 32]) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        require!(pet.vrf_pending, HatchiError::NoRollPending);
        let roll = vrf_sdk::rnd::random_u8_with_range(&randomness, 0, 99);
        let food_type: usize = match roll {
            0..=39 => 0,
            40..=69 => 1,
            70..=94 => 2,
            _ => 3,
        };
        let qty = 1 + (randomness[3] % 2);
        pet.pantry[food_type] =
            pet.pantry[food_type].saturating_add(qty).min(PANTRY_MAX_PER_TYPE);
        pet.last_food_claim_ts = now;
        pet.vrf_pending = false;
        emit!(FoodDropEvent {
            pet: pet.key(),
            food_type: food_type as u8,
            quantity: qty,
            randomness,
        });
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
        pet.care_count = pet.care_count.saturating_add(1);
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
        pet.care_count = pet.care_count.saturating_add(1);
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
        pet.last_cleaned_ts = now;
        pet.last_food_claim_ts = 0;
        pet.pantry = [1, 0, 0, 0]; // one starter berry
        pet.care_count = 0;
        pet.name = [0; 16];
        pet.asleep = false;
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
        pet.last_cleaned_ts = now;
        pet.last_food_claim_ts = 0;
        pet.pantry = [1, 0, 0, 0]; // one starter berry
        pet.care_count = 0;
        pet.name = [0; 16];
        pet.asleep = false;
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

    /// The heartbeat: called autonomously by an ER crank (no signer — the
    /// logic is fully deterministic). Materializes decay on-chain and runs
    /// the sleep cycle: an exhausted Hatchi curls up by itself, recharges,
    /// and wakes — real transactions while nobody is watching.
    pub fn tick(ctx: Context<PetTick>) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        if pet.stage == STAGE_EGG {
            return Ok(());
        }
        if pet.asleep {
            pet.energy = clamp_add(pet.energy, SLEEP_REGEN_PER_TICK);
            // Hunger still ticks down (half rate) while sleeping.
            let elapsed_min =
                (now.saturating_sub(pet.last_action_ts).max(0) as u64) / 60;
            pet.hunger = pet
                .hunger
                .saturating_sub(((elapsed_min * DECAY_HUNGER_PER_MIN) / 2).min(255) as u8);
            if pet.energy >= WAKE_ENERGY {
                pet.asleep = false;
            }
        } else {
            pet.apply_decay(now);
            if pet.energy == 0 {
                pet.asleep = true;
            }
        }
        pet.last_action_ts = now;
        Ok(())
    }

    /// Schedule the autonomous heartbeat: an ER crank that invokes `tick`
    /// every `interval_ms` for `iterations` runs. Owner- or session-signed.
    pub fn schedule_lifecycle(
        ctx: Context<ScheduleLifecycle>,
        task_id: u64,
        interval_ms: u64,
        iterations: u64,
    ) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        ctx.accounts
            .pet
            .assert_authority(&ctx.accounts.payer.key(), now)?;
        let tick_ix = SolInstruction {
            program_id: crate::ID,
            accounts: vec![SolAccountMeta::new(ctx.accounts.pet.key(), false)],
            data: anchor_lang::InstructionData::data(&crate::instruction::Tick {}),
        };
        let ix_data = bincode::serialize(&MagicBlockInstruction::ScheduleTask(
            ScheduleTaskArgs {
                task_id: task_id as i64,
                execution_interval_millis: interval_ms as i64,
                iterations: iterations as i64,
                instructions: vec![tick_ix],
            },
        ))
        .map_err(|_| error!(HatchiError::CrankEncoding))?;
        let schedule_ix = SolInstruction::new_with_bytes(
            MAGIC_PROGRAM_ID,
            &ix_data,
            vec![
                SolAccountMeta::new(ctx.accounts.payer.key(), true),
                SolAccountMeta::new(ctx.accounts.pet.key(), false),
            ],
        );
        invoke(
            &schedule_ix,
            &[
                ctx.accounts.payer.to_account_info(),
                ctx.accounts.pet.to_account_info(),
            ],
        )?;
        Ok(())
    }

    /// Playdate: your Hatchi visits a friend's — BOTH gain happiness in one
    /// transaction. Wholesome on-chain multiplayer; no servers, no lobby.
    pub fn playdate(ctx: Context<Playdate>) -> Result<()> {
        let now = Clock::get()?.unix_timestamp;
        let pet = &mut ctx.accounts.pet;
        pet.assert_authority(&ctx.accounts.authority.key(), now)?;
        pet.require_hatched()?;
        pet.apply_decay(now);
        pet.happiness = clamp_add(pet.happiness, PLAYDATE_HAPPINESS);
        pet.energy = pet.energy.saturating_sub(5);
        pet.care_count = pet.care_count.saturating_add(1);
        pet.asleep = false;
        pet.last_action_ts = now;

        let friend = &mut ctx.accounts.friend_pet;
        friend.require_hatched()?;
        friend.apply_decay(now);
        friend.happiness = clamp_add(friend.happiness, PLAYDATE_HAPPINESS);
        friend.last_action_ts = now;
        emit!(PlaydateEvent {
            pet: pet.key(),
            friend: friend.key(),
        });
        Ok(())
    }

    /// Close a pet account and refund its rent to the owner. Exists for
    /// layout migrations (old-version accounts can't deserialize) and for
    /// players who want a truly fresh start. Owner check reads the stored
    /// owner bytes directly so it works on ANY historical layout.
    pub fn close_pet(ctx: Context<ClosePet>) -> Result<()> {
        let pet_info = &ctx.accounts.pet;
        {
            let data = pet_info.try_borrow_data()?;
            require!(data.len() >= 40, HatchiError::NotPetOwner);
            let stored_owner = Pubkey::try_from(&data[8..40])
                .map_err(|_| error!(HatchiError::NotPetOwner))?;
            require_keys_eq!(
                stored_owner,
                ctx.accounts.owner.key(),
                HatchiError::NotPetOwner
            );
        }
        let lamports = pet_info.lamports();
        **pet_info.try_borrow_mut_lamports()? = 0;
        **ctx
            .accounts
            .owner
            .to_account_info()
            .try_borrow_mut_lamports()? += lamports;
        pet_info.try_borrow_mut_data()?.fill(0);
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
        init_if_needed,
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

#[derive(Accounts)]
pub struct ClosePet<'info> {
    #[account(mut)]
    pub owner: Signer<'info>,
    /// CHECK: PDA validated by seeds; owner validated against stored bytes
    /// (works across account-layout versions).
    #[account(mut, seeds = [PET_SEED, owner.key().as_ref()], bump)]
    pub pet: AccountInfo<'info>,
}

/// Crank-invoked: no signer — tick logic is deterministic and harmless.
#[derive(Accounts)]
pub struct PetTick<'info> {
    #[account(mut)]
    pub pet: Account<'info, Pet>,
}

#[derive(Accounts)]
pub struct ScheduleLifecycle<'info> {
    #[account(mut)]
    pub payer: Signer<'info>,
    #[account(mut)]
    pub pet: Account<'info, Pet>,
    /// CHECK: MagicBlock magic program (validated by address)
    #[account(address = MAGIC_PROGRAM_ID)]
    pub magic_program: UncheckedAccount<'info>,
}

#[derive(Accounts)]
pub struct Playdate<'info> {
    pub authority: Signer<'info>,
    #[account(mut)]
    pub pet: Account<'info, Pet>,
    #[account(mut, constraint = friend_pet.key() != pet.key() @ HatchiError::PlaydateWithSelf)]
    pub friend_pet: Account<'info, Pet>,
}

#[commit]
#[derive(Accounts)]
pub struct CommitPet<'info> {
    #[account(mut)]
    pub payer: Signer<'info>,
    /// CHECK: only passed to the commit/undelegate intent — never
    /// deserialized, so this works on any historical account layout.
    #[account(mut)]
    pub pet: AccountInfo<'info>,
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
    pub last_cleaned_ts: i64,
    pub last_food_claim_ts: i64,
    /// Claimed-but-uneaten food per type (VRF drops).
    pub pantry: [u8; FOOD_TYPES],
    /// Lifetime care actions (feeds, plays, rests, cleans).
    pub care_count: u16,
    /// UTF-8, zero-padded — set by the owner.
    pub name: [u8; 16],
    /// Autonomous sleep state, driven by the crank ticks.
    pub asleep: bool,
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
pub struct FoodDropEvent {
    pub pet: Pubkey,
    pub food_type: u8,
    pub quantity: u8,
    pub randomness: [u8; 32],
}

#[event]
pub struct PlaydateEvent {
    pub pet: Pubkey,
    pub friend: Pubkey,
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
    #[msg("Unknown food type")]
    UnknownFood,
    #[msg("No food of that type in the pantry — claim a drop first")]
    PantryEmpty,
    #[msg("Food drop cooldown is still running")]
    FoodClaimCooldown,
    #[msg("Failed to encode the crank schedule")]
    CrankEncoding,
    #[msg("A Hatchi can't playdate itself")]
    PlaydateWithSelf,
    #[msg("A pet already lives at this address")]
    PetAlreadyExists,
}
