#!/usr/bin/env bash
# Build + deploy/upgrade the hatchi program on devnet and refresh the IDL.
# Uses ~/.config/solana/id.json (the dedicated deploy wallet — do NOT use
# rugrace.json, another process drains it).
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a
cd program
anchor build
solana program deploy target/deploy/hatchi.so \
  --program-id target/deploy/hatchi-keypair.json \
  --keypair ~/.config/solana/id.json \
  -u "$RPC_URL"
echo "IDL: program/target/idl/hatchi.json"
