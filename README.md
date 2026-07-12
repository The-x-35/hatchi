# Hatchi 🥚

**Your onchain companion, hatched fair.**

A Tamagotchi whose entire life lives on Solana: hatch an egg, raise the
creature, watch it evolve — with **hatching, traits, and rare mutations
decided by verifiable randomness (VRF)**, and every interaction running
**instant + gasless on a MagicBlock Ephemeral Rollup**. No game server, no
rigged rolls, and the pet is a real, tradeable on-chain asset.

Built for the **Solana Blitz hackathon** (MagicBlock × Solana Mobile).

- Program (devnet): [`5Lf291dTqbVbyUkBdEEhSha5fjNTUoGUd9c9k6L3Qm8s`](https://explorer.solana.com/address/5Lf291dTqbVbyUkBdEEhSha5fjNTUoGUd9c9k6L3Qm8s?cluster=devnet)
- Stack: Anchor 0.32.1 + `ephemeral-rollups-sdk` 0.15.5 (`anchor-compat`, `vrf`) · Flutter + **pure-Dart instruction building** (no JS/TS anywhere)

## How it works

```
┌────────────────────┐    mint: init + session + delegate    ┌─────────────────────────┐
│  Solana devnet     │ ────────────────────────────────────▶ │  MagicBlock Ephemeral   │
│  (base layer)      │         (ONE wallet approval)         │  Rollup (devnet-as)     │
│                    │                                       │                         │
│  · pet PDA rent    │ ◀──────────────────────────────────── │  · hatch (VRF) ~2s      │
│  · settled state   │        commit / undelegate            │  · feed/play/rest ~50ms │
│  · transfers       │                                       │  · zero fees, no popups │
└────────────────────┘                                       └─────────────────────────┘
```

### The signing rule that makes it feel good

**The wallet only ever signs ordinary base-layer transactions. The session
key signs everything on the Ephemeral Rollup.**

This isn't just UX polish — it's a correctness requirement we learned the
hard way: mobile wallets simulate every sign request, and a transaction
carrying an **ER blockhash can't be simulated on any public network**, so
the wallet sheet stalls and can't even label the network correctly. Keep
wallet signatures on the base layer and everything is a normal devnet
transaction the wallet fully understands.

0. **VRF food drops** — tap the gift button and the ephemeral-vrf oracle
   rolls what falls from the sky (Berry 40% / Fish 30% / Cake 25% / Golden
   Tonic 5%, quantity 1–2) straight into an on-chain pantry inside the pet
   account. Feeding **drags a claimed food to the pet's mouth** and burns it
   with per-food effects — a real transaction per bite session.
1. **Mint (one wallet approval)** — a single base-layer transaction runs
   `initialize_pet` (create the PDA, `["pet", owner]`), `create_session`
   (authorize an ephemeral device key with a 24h expiry — the session lives
   *inside* the pet account), and `delegate_pet` (hand the PDA to the
   Delegation Program so the ER executes on it).
2. **Hatch — no wallet prompt at all.** The session key signs `request_hatch`
   on the ER; the program CPIs into ephemeral-vrf against the **delegated
   oracle queue**; the oracle calls back `callback_hatch` with 32 bytes of
   verifiable randomness deciding species, six trait bytes, and rarity
   (60/25/10/4/1%). The roll is a real transaction you can open in an
   explorer.
3. **Care + decay** — every playroom interaction is a session-signed ER
   transaction: drag food → `feed(food_type)`, fling the ball and the pet
   catches it → `play`, swipe the 💩 (accrued deterministically from
   `last_cleaned_ts`) → `clean`, lights-out → `rest`, and the name banner
   writes `set_name` on-chain. All:
   ~50ms, zero fees, zero popups (the session key holds 0 SOL — ER
   transactions are gasless). Stats decay deterministically from
   `last_action_ts` (2/2/1 points per minute). Neglect makes a Hatchi sad or
   sleepy — never dead.
4. **Evolve** — after ≥90s in a stage with average stats ≥40,
   `request_evolve` rolls VRF again: stage advances, with a **15% chance of
   a rare mutation** (golden aura / crystal horns / star-marked).
5. **Trade** — the pet settles back to base layer (undelegate needs no
   authority — any 0-SOL throwaway key can pay the free ER fee), then one
   normal wallet signature runs `transfer_pet`. The account address stays
   stable; ownership changes; the session key is cleared.
6. **Self-healing sessions** — if the session expires or a pet arrives from
   another wallet, the app undelegates (throwaway key), then one base-layer
   approval re-authorizes a session and re-delegates. The wallet never sees
   an ER transaction.

### The pure-Dart trick

There is no MagicBlock or Anchor SDK for Dart — so `packages/hatchi_chain`
hand-builds every instruction from the exported IDL: 8-byte discriminator
(`sha256("global:<name>")[..8]`) + Borsh args + the exact account order,
including the delegation buffer/record/metadata PDAs and the VRF
`program_identity`/queue accounts. The Flutter app and the CLI test tools
share this package; **zero servers, zero JS**.

### It's ALIVE — the autonomous heartbeat

The single coolest trick in the stack: after hatching, the app schedules a
**MagicBlock crank** — the Ephemeral Rollup itself invokes `tick` every few
seconds, forever, with **no server and no one online**. Stats decay as real
transactions, an exhausted Hatchi falls asleep by itself, recharges, and
wakes up. Open the pet account while the phone is in your pocket and watch
the heartbeat land. A 💓 chip in the app pulses on every autonomous tick.

### Playdates & the Nursery

`playdate` is one transaction that makes **two pets happier at once** —
wholesome on-chain multiplayer with no lobby and no backend. The **Nursery**
screen scans every Hatchi in existence straight off the chain
(`getProgramAccounts`), renders them all live (sorted by care), and lets you
visit any of them.

### The playroom

The home screen is a Talking-Tom-style stage, not a button grid: the
creature is a **3D perspective rig** that leans with device tilt
(gyroscope parallax across room layers) and follows your finger with its
eyes; poke it and it giggles. A health ring blends the three stats minus
mess; sickness shows when anything hits zero (recoverable — no permadeath).
An **Android home-screen widget** shows a live PNG snapshot of the creature
with its stats, updated by the app.

## Repo layout

```
program/                Anchor program `hatchi` (delegation hooks + VRF CPI)
packages/hatchi_chain/  pure-Dart chain layer + CLI tools (bin/e2e_lifecycle.dart)
app/                    Flutter app (Seeker/Android, Mobile Wallet Adapter)
scripts/                run_app.sh · build_apk.sh · deploy_program.sh · e2e.sh
```

## Running it

Prereqs: Flutter 3.41+, an Android device with an MWA wallet (Solana
Seeker), Solana CLI + Anchor 0.32.1 only if redeploying the program.

```bash
cp .env.example .env           # put your devnet RPC url in RPC_URL
./scripts/e2e.sh --fast        # prove the whole chain flow headlessly (~60s)
./scripts/run_app.sh           # run on the connected Seeker
```

The wallet needs a little devnet SOL (~0.01) for the one base-layer mint
transaction; everything on the ER is free. The RPC key is injected at build
time via `--dart-define` from your gitignored `.env` — it is never in source.

## Demo script (≈90 seconds)

1. **Connect** — tap *Connect Wallet*, approve. Everything you'll see is a
   real devnet transaction.
2. **Mint** — tap *Mint my egg*: **one** wallet approval creates the pet,
   authorizes the session key, and delegates it to the Ephemeral Rollup.
3. **Hatch (money shot)** — tap the egg 3× (it cracks); the VRF request goes
   to the oracle **with no wallet prompt**, and the reveal lands with a
   rarity flourish. Tap *"Provably fair — view the VRF roll"*.
4. **Care** — spam Feed/Play/Rest. Point at the **⚡ ER · gasless** badge:
   no popups, no fees, ~50ms confirms.
5. **Evolve** — after the 90s gate (keep stats up!), tap *Evolve*: VRF rolls
   again; with luck the 15% mutation hits and the gold fanfare plays.
6. **Prove it** — Details screen: traits, rarity, the pet account, and the
   VRF transactions in the explorer. Settings → *Commit to base layer*, then
   open the pet account on Solana Explorer: the state is really there.
7. **Gift** — Trade screen, paste a friend's address: the pet settles to
   base, one wallet signature reassigns ownership forever.

## Design decisions & hard-won lessons

- **Wallet signs base-layer only; session key signs the ER** — see above.
  Wallets stall on (and mislabel) sign requests whose blockhash they cannot
  simulate.
- **Session keys are in-account** (`session_key` + `session_expiry` fields
  on the Pet, actions accept owner OR unexpired session): fewer cloned
  accounts on the ER, no extra program dependency, and the session can be
  authorized on the base layer *before* delegation — which is what makes the
  one-approval mint possible.
- **MWA on Flutter**: `scenario.startActivityForResult(null)` must be
  fire-and-forget **before** `await scenario.start()` — awaiting it first
  deadlocks the association handshake and Android kills the app. Add the
  `solana-wallet` `<queries>` intent to the manifest for Android 11+.
- **VRF queues**: requests from inside the ER must use the delegated queue
  (`5hBR…`); base-layer requests use the default queue. Both `#[vrf]` (on
  the request context) and `#[vrf_callback]` (identity check on the
  callback) are required — omit the latter and randomness can be spoofed.
- **Undelegate is permissionless by design** (any payer): it only moves
  execution back to the base layer — state is committed either way — and
  it's what makes wallet-free session repair possible. Documented trade-off
  for a weekend build.
- **No permadeath**, stats clamp to [0,100], checked math, `vrf_pending`
  guards make rolls idempotent, evolution gated on-chain (age + care),
  transfers clear sessions. Demo-friendly constants: 90s evolution gate,
  per-minute decay — real time, filmable in one take.

## Verifying the randomness

Every hatch/evolve shows its VRF transaction. Open it and you'll see the
`Vrf1RNU…` oracle program invoking `callback_hatch`/`callback_evolve` on the
hatchi program signed by the scoped `vrf_program_identity` — randomness the
program (and we) provably cannot forge. ER transactions are viewable in
Solana Explorer via its custom-RPC mode pointed at
`https://devnet-as.magicblock.app`.

## Docs & references

- MagicBlock docs: https://docs.magicblock.gg
- ER quickstart: https://docs.magicblock.gg/pages/ephemeral-rollups-ers/how-to-guide/quickstart
- Ephemeral Rollups SDK: https://github.com/magicblock-labs/ephemeral-rollups-sdk
- Ephemeral VRF: https://github.com/magicblock-labs/ephemeral-vrf
- MagicBlock dev skill (used throughout): https://github.com/magicblock-labs/magicblock-dev-skill
- Solana Mobile / MWA: https://docs.solanamobile.com
