#!/usr/bin/env bash
# Install in place (adb install -r; never uninstalls or clears data), then launch MainActivity.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
source scripts/device.sh
[ -f "$FM_APK" ] || { echo "No APK at $FM_APK; run scripts/build.sh" >&2; exit 1; }
adb -s "$ANDROID_SERIAL" install -r "$FM_APK"
adb -s "$ANDROID_SERIAL" shell am start -n "$FM_ACTIVITY" >/dev/null
echo "installed and launched $FM_ACTIVITY"
