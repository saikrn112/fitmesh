#!/usr/bin/env bash
# Bring FitMesh to the front (triggers a refresh) and print its hc_status log line:
# Health Connect SDK status and granted permissions as booleans only.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
source scripts/device.sh
adb -s "$ANDROID_SERIAL" shell am start -n "$FM_ACTIVITY" >/dev/null
for _ in $(seq 1 15); do
  sleep 1
  pid=$(adb -s "$ANDROID_SERIAL" shell pidof -s "$FM_PKG" | tr -d '\r' || true)
  [ -n "$pid" ] || continue
  line=$(adb -s "$ANDROID_SERIAL" logcat --pid="$pid" -d -s "$FM_TAG:V" | grep -E 'hc_status|refresh failed' | tail -n 1 || true)
  if [ -n "$line" ]; then echo "${line#*: }"; exit 0; fi
done
echo "no hc_status line yet (has 'Agree and register' been tapped?)" >&2; exit 1
