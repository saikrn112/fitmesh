#!/usr/bin/env bash
# Build the release app (signed with the FitMesh release key) for Google Play and sideloading.
#   scripts/build_release.sh   -> dist/FitMesh-<version>.aab (upload to Play) + dist/FitMesh-<version>.apk
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
[ -f android/keystore.properties ] || { echo "Missing android/keystore.properties (restore from your secrets backup)" >&2; exit 1; }
AAPT="$ANDROID_HOME/build-tools/35.0.0/aapt"
mkdir -p dist
# Play channel: the .aab for the store (no self-updater).
(cd android && ./gradlew :app:bundleRelease -Pfitmesh.channel=play --console=plain -q)
# Direct channel: sideloaded APK that updates itself until Play takes over (same key).
(cd android && ./gradlew :app:assembleRelease -Pfitmesh.channel=direct --console=plain -q)
APK=android/app/build/outputs/apk/release/app-release.apk
VER=$("$AAPT" dump badging "$APK" | sed -nE "s/.*versionCode='([0-9]+)' versionName='([^']+)'.*/\2-\1/p")
cp android/app/build/outputs/bundle/release/app-release.aab "dist/FitMesh-$VER.aab"
cp "$APK" "dist/FitMesh-$VER.apk"
if "$AAPT" dump permissions "dist/FitMesh-$VER.apk" | grep -qE "WRITE_(STEPS|SLEEP)"; then
  echo "release APK must not request Health Connect WRITE permissions" >&2; exit 1
fi
"$ANDROID_HOME/build-tools/35.0.0/apksigner" verify --print-certs "dist/FitMesh-$VER.apk" | grep -m1 "SHA-256"
echo "Play upload (play channel):      dist/FitMesh-$VER.aab"
echo "Sideload APK (direct, self-updates): dist/FitMesh-$VER.apk"
