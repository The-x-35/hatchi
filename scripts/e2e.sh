#!/usr/bin/env bash
# Full on-chain lifecycle test (init → delegate → session → VRF hatch →
# care → VRF evolve → transfer → undelegate → settle). Add --fast to skip
# the 90s evolution gate.
set -euo pipefail
cd "$(dirname "$0")/../packages/hatchi_chain"
dart pub get >/dev/null
dart run bin/e2e_lifecycle.dart "$@"
