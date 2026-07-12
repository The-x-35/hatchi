# Hatchi 🥚

**Your onchain companion, hatched fair.**

A Tamagotchi whose entire life lives on Solana: hatch an egg, raise the
creature, watch it evolve — with **hatching, traits, and rare mutations
decided by verifiable randomness (VRF)**, and every interaction running
**instant + gasless on a MagicBlock Ephemeral Rollup**. No game server, no
rigged rolls, and the pet is a real, tradeable on-chain asset.

Built for the **Solana Blitz hackathon** (MagicBlock × Solana Mobile).

- Program (devnet): [`5Lf291dTqbVbyUkBdEEhSha5fjNTUoGUd9c9k6L3Qm8s`](https://explorer.solana.com/address/5Lf291dTqbVbyUkBdEEhSha5fjNTUoGUd9c9k6L3Qm8s?cluster=devnet)
- Stack: Anchor 0.32.1 + `ephemeral-rollups-sdk` 0.15.5 (`anchor-compat`, `vrf`) · Flutter 3.41 + pure-Dart instruction building (no JS/TS anywhere)

## How it works

```
┌────────────────────┐   initialize_pet + delegate_pet    ┌─────────────────────────┐
│  Solana devnet     │ ─────────────────────────────────▶ │  MagicBlock Ephemeral   │
│  (base layer)      │                                    │  Rollup (devnet-as)     │
│                    │ ◀───────────────────────────────── │                         │
│  · pet PDA rent    │     commit / undelegate            │  · feed/play/rest ~50ms │
│  · settled state   │     (state settles back)           │  · zero fees            │
│  · tradeable asset │                                    │  · VRF oracle callbacks │
└────────────────────┘                                    └─────────────────────────┘
```

1. **Delegate** — `initialize_pet` creates the pet PDA (`["pet", owner]`),
   `delegate_pet` hands it to the Delegation Program so the ER can execute on
   it. One wallet approval, both instructions in one transaction.
2. **Session key** — the app generates an ephemeral device keypair; the wallet
   signs `create_session(session_key, expiry)` once. After that every
   feed/play/rest is signed locally by the session key (which also pays the
   **zero** ER fee — it holds no SOL at all) so there are no wallet popups.
3. **VRF hatch** — `request_hatch` CPIs into the ephemeral-vrf program against
   the **delegated oracle queue**; the oracle calls back `callback_hatch` with
   32 bytes of verifiable randomness that decide species, six trait bytes, and
   the rarity tier (60/25/10/4/1%). The roll is a real transaction you can
   open in an explorer.
4. **Care + decay** — stats decay deterministically from `last_action_ts`
   (2/2/1 points per minute). Neglect makes a Hatchi sad or sleepy — never
   dead (no permadeath, it's wholesome).
5. **Evolve** — after ≥90s in a stage with average stats ≥40,
   `request_evolve` rolls VRF again: the stage advances and there's a **15%
   chance of a rare mutation** (golden aura / crystal horns / star-marked).
6. **Trade** — `transfer_pet` reassigns the owner (the account address stays
   stable), clears the session key, and a commit settles it to base layer.
7. **Settle** — `commit_pet` / `undelegate_pet` schedule intents through
   `MagicIntentBundleBuilder`; the ER validator writes the state back to
   Solana where anyone can verify it.

### The pure-Dart trick

There is no MagicBlock or Anchor SDK for Dart — so `packages/hatchi_chain`
hand-builds every instruction from the exported IDL: 8-byte discriminator
(`sha256("global:<name>")[..8]`) + Borsh args + the exact account order,
including the delegation buffer/record/metadata PDAs and the VRF
`program_identity`/queue accounts. The Flutter app and the CLI test tools
share this package; **zero servers, zero JS**.

## Repo layout

```
program/            Anchor program `hatchi` (delegation hooks + VRF CPI)
packages/hatchi_chain/  pure-Dart chain layer + CLI tools (bin/e2e_lifecycle.dart)
app/                Flutter app (Seeker/Android, MWA)
scripts/            run_app.sh · build_apk.sh · deploy_program.sh · e2e.sh
```

## Running it

Prereqs: Flutter 3.41+, Android device with an MWA wallet (Seeker), Solana
CLI + Anchor 0.32.1 only if redeploying the program.

```bash
cp .env.example .env           # put your devnet RPC url in RPC_URL
./scripts/e2e.sh --fast        # prove the whole chain flow headlessly (~90s)
./scripts/run_app.sh           # run on the connected Seeker
```

The wallet needs a little devnet SOL (~0.01) for the one base-layer mint
transaction; everything on the ER is free. Get devnet SOL from a faucet into
the Seeker wallet address before demoing.

### Program redeploys

`./scripts/deploy_program.sh` — uses `~/.config/solana/id.json` as upgrade
authority. A full upgrade needs ~2.6 SOL transient buffer rent on devnet.

## Demo script (≈90 seconds)

1. **Connect** — open Hatchi on the Seeker, tap *Connect Wallet*, approve in
   the wallet. ("Everything you'll see is a real devnet transaction.")
2. **Mint** — tap *Mint my egg*: one wallet approval creates the pet PDA and
   delegates it to the Ephemeral Rollup; a second authorizes the session key.
3. **Hatch (money shot)** — tap the egg 3× (it cracks), the VRF request goes
   to the oracle, and the reveal lands with rarity flourish. Tap *"Provably
   fair — view the VRF roll"* to show the actual randomness transaction.
4. **Care** — spam Feed/Play/Rest. Point at the **⚡ ER · gasless** badge: no
   wallet popups, no fees, ~50ms confirms, session-key signed.
5. **Evolve** — after the 90s gate (keep stats up!), tap *Evolve*: VRF rolls
   again; with luck the 15% mutation hits and the gold fanfare plays.
6. **Prove it** — Details screen: traits, rarity, pet account, VRF txs on
   explorer. Settings → *Commit to base layer*, open the pet account on
   Solana Explorer: the state is really there.
7. **Gift** — Trade screen, paste a friend's address, send it. Their app
   finds the pet waiting (owner-scan via `getProgramAccounts`).

## Design decisions

- **Session keys are in-account** (`session_key` + `session_expiry` on the
  Pet), not the external session-keys program: fewer cloned accounts on the
  ER, one less dependency, same UX and security model (wallet-authorized
  ephemeral signer with expiry; tap instructions accept owner OR unexpired
  session key). The MagicBlock session-keys program is a drop-in swap later.
- **Hatch runs on the ER** (delegated queue `5hBR…`) so the reveal is
  near-instant; ER transactions are verifiable via Solana Explorer's custom
  RPC mode pointed at the ER endpoint.
- **No permadeath**, stats clamp to [0,100], checked math everywhere,
  `vrf_pending` guards make rolls idempotent, evolution is gated on-chain
  (age + care), transfers clear sessions.
- **Demo-friendly constants**: 90s evolution gate, per-minute decay — real
  time, but filmable in one take.

## Docs & references

- MagicBlock docs: https://docs.magicblock.gg
- ER quickstart: https://docs.magicblock.gg/pages/ephemeral-rollups-ers/how-to-guide/quickstart
- Ephemeral Rollups SDK: https://github.com/magicblock-labs/ephemeral-rollups-sdk
- Ephemeral VRF: https://github.com/magicblock-labs/ephemeral-vrf
- MagicBlock dev skill (used throughout): https://github.com/magicblock-labs/magicblock-dev-skill
- Solana Mobile / MWA: https://docs.solanamobile.com
- MWA gotcha we hit: `scenario.startActivityForResult` must be
  fire-and-forget **before** `await scenario.start()` — awaiting it first
  deadlocks the association handshake and the OS kills the app.

## Verifying the randomness

Every hatch/evolve shows its VRF transaction. Open it and you'll see the
`Vrf1RNU…` program invoking `callback_hatch`/`callback_evolve` on the hatchi
program with the oracle's `vrf_program_identity` signer — randomness the
program (and we) provably cannot forge.
