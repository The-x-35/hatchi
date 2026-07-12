#!/usr/bin/env bash
# Run the Hatchi app on a connected Seeker/Android device with the RPC key
# injected from the gitignored .env (never baked into source).
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a
cd app
flutter run \
  --dart-define=RPC_URL="$RPC_URL" \
  --dart-define=ER_RPC="${ER_ENDPOINT:-https://devnet-as.magicblock.app}" \
  --dart-define=ER_VALIDATOR="${ER_VALIDATOR:-MAS1Dt9qreoRMQ14YQuhg8UTZMMzDdKhmkZMECCzk57}" \
  "$@"
