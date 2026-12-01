#!/usr/bin/env bash
# Run Firestore security-rules tests against the local emulator (no real project touched).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
(cd tests/rules && npm install --silent --no-audit --no-fund)
npx --yes firebase-tools@13.29.1 emulators:exec --only firestore --project demo-fitmesh \
  "cd tests/rules && npm test"
