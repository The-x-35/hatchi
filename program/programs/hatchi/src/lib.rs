//! Hatchi — an on-chain Tamagotchi whose live state runs on a MagicBlock
//! Ephemeral Rollup. Milestone 0 subset: create a pet, delegate it to the ER,
//! feed it there, and commit/undelegate back to base layer.
//!
//! Lifecycle: initialize_pet + delegate_pet (base layer, wallet-signed)
//!            → feed/play/rest (ER, instant + gasless)
//!            → commit / undelegate (sent to ER, settled on base layer).

use anchor_lang::prelude::*;
use ephemeral_rollups_sdk::anchor::{commit, delegate, ephemeral};
use ephemeral_rollups_sdk::cpi::DelegateConfig;
use ephemeral_rollups_sdk::ephem::MagicIntentBundleBuilder;

declare_id!("28qASYHuHJ9b9F8wjLXekVMrq7x6d47WWEYVdxJ9EucF");

pub const PET_SEED: &[u8] = b"pet";

pub const STAGE_EGG: u8 = 0;
pub const STAGE_HATCHLING: u8 = 1;
pub const STAGE_JUVENILE: u8 = 2;
pub const STAGE_ADULT: u8 = 3;

pub const STAT_MAX: u8 = 100;
pub const FEED_HUNGER_GAIN: u8 = 20;

#[ephemeral]
#[program]
pub mod hatchi {
    use super::*;

    /// Create the pet PDA. `owner` need not sign — the payer covers rent, so a
    /// pet can be initialized for any wallet (the app passes the MWA wallet).
    pub fn initialize_pet(ctx: Context<InitializePet>, owner: Pubkey) -> Result<()> {
        let pet = &mut ctx.accounts.pet;
        let now = Clock::get()?.unix_timestamp;
        pet.owner = owner;
        pet.created_ts = now;
        pet.birth_ts = 0;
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

    /// Feed the pet — runs on the ER, instant and gasless.
    /// Milestone 0: owner-signed. Session-key auth lands in Milestone 1.
    pub fn feed(ctx: Context<PetAction>) -> Result<()> {
        let pet = &mut ctx.accounts.pet;
        pet.hunger = pet.hunger.saturating_add(FEED_HUNGER_GAIN).min(STAT_MAX);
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

#[derive(Accounts)]
pub struct PetAction<'info> {
    pub owner: Signer<'info>,
    #[account(
        mut,
        seeds = [PET_SEED, owner.key().as_ref()],
        bump = pet.bump,
        has_one = owner @ HatchiError::NotPetOwner
    )]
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
    pub created_ts: i64,
    /// Set by the VRF hatch callback (Milestone 2).
    pub birth_ts: i64,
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

#[error_code]
pub enum HatchiError {
    #[msg("Signer is not the pet's owner")]
    NotPetOwner,
}
