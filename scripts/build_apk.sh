#!/usr/bin/env bash
# Build a release APK with the RPC key injected from .env.
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a
cd app
flutter build apk --release \
  --dart-define=RPC_URL="$RPC_URL" \
  --dart-define=ER_RPC="${ER_ENDPOINT:-https://devnet-as.magicblock.app}" \
  --dart-define=ER_VALIDATOR="${ER_VALIDATOR:-MAS1Dt9qreoRMQ14YQuhg8UTZMMzDdKhmkZMECCzk57}"
echo "APK: app/build/app/outputs/flutter-apk/app-release.apk"
