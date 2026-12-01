#!/usr/bin/env bash
# DEBUG BUILDS ONLY, developer test phones only (never a participant's phone).
# Writes or deletes obviously synthetic steps/sleep records in Health Connect via the app.
#   scripts/fake_data.sh seed|clear
# Needs a dev-tools build (FITMESH_DEVTOOLS=1 scripts/build.sh) and its WRITE_STEPS/WRITE_SLEEP permissions,
# granted by hand via "Allow health access".
set -euo pipefail
cd "$(dirname "$0")/.."
op="${1:-}"; case "$op" in seed|clear|seed-stale) ;; *) echo "usage: $0 seed|clear|seed-stale" >&2; exit 64;; esac
source scripts/env.sh
source scripts/device.sh
adb -s "$ANDROID_SERIAL" shell dumpsys package "$FM_PKG" | grep -q 'DEBUGGABLE' \
  || { echo "installed FitMesh is not a debug build" >&2; exit 1; }
since=$(adb -s "$ANDROID_SERIAL" shell "date +'%m-%d %H:%M:%S.000'" | tr -d '\r')
adb -s "$ANDROID_SERIAL" shell am start -n "$FM_ACTIVITY" --es org.fitmesh.app.debug.SYNTHETIC "$op" >/dev/null
for _ in $(seq 1 30); do
  sleep 1
  pid=$(adb -s "$ANDROID_SERIAL" shell pidof -s "$FM_PKG" | tr -d '\r' || true)
  [ -n "$pid" ] || continue
  out=$(adb -s "$ANDROID_SERIAL" logcat --pid="$pid" -d -T "$since" -s "$FM_TAG:V" 2>/dev/null | grep -E "debug synthetic (seed|clear) (ok|error)" | tail -n 1 || true)
  if [ -n "$out" ]; then echo "${out#*: }"; case "$out" in *" ok"*) exit 0;; *) exit 2;; esac; fi
done
echo "timed out; see scripts/logs.sh" >&2; exit 1
