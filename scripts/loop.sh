#!/usr/bin/env bash
# One iteration of the dev loop: build -> install -r -> launch -> wait -> log summary.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
./install.sh
sleep "${WAIT:-8}"
echo "--- hc status"; ./hc_status.sh || true
echo "--- recent FitMesh logs"; ./logs.sh 20
