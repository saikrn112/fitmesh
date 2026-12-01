#!/usr/bin/env bash
# Trigger a manual (foreground) sync via the debug-only MainActivity extra and wait for the result.
# Debug builds only; the release app ignores the extra.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
source scripts/device.sh
adb -s "$ANDROID_SERIAL" shell dumpsys package "$FM_PKG" | grep -q 'DEBUGGABLE' \
  || { echo "installed FitMesh is not a debug build; use the Sync now button" >&2; exit 1; }
since=$(adb -s "$ANDROID_SERIAL" shell "date +'%m-%d %H:%M:%S.000'" | tr -d '\r')
adb -s "$ANDROID_SERIAL" shell am start -n "$FM_ACTIVITY" --ez org.fitmesh.app.debug.SYNC_NOW true >/dev/null
echo "sync requested at device time $since; waiting (up to ${WAIT:-150}s)..."
for _ in $(seq 1 "${WAIT:-150}"); do
  sleep 1
  pid=$(adb -s "$ANDROID_SERIAL" shell pidof -s "$FM_PKG" | tr -d '\r' || true)
  [ -n "$pid" ] || continue
  out=$(adb -s "$ANDROID_SERIAL" logcat --pid="$pid" -d -T "$since" -s "$FM_TAG:V" 2>/dev/null | grep -E 'sync (ok|error|skipped)' | tail -n 1 || true)
  if [ -n "$out" ]; then
    echo "${out#*: }"
    case "$out" in *"sync ok"*) exit 0;; *) exit 2;; esac
  fi
done
echo "timed out waiting for a sync result; see scripts/logs.sh" >&2; exit 1
