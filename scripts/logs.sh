#!/usr/bin/env bash
# FitMesh app logs only: current app PID, tag FitMesh, dumped (-d). Never full device logs.
#   scripts/logs.sh [LINES]      (default 40)
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
source scripts/device.sh
pid=$(adb -s "$ANDROID_SERIAL" shell pidof -s "$FM_PKG" | tr -d '\r' || true)
[ -n "$pid" ] || { echo "FitMesh is not running (no PID)"; exit 0; }
adb -s "$ANDROID_SERIAL" logcat --pid="$pid" -d -s "$FM_TAG:V" | grep -v '^---------' | tail -n "${1:-40}"
