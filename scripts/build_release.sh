#!/usr/bin/env bash
# Build the release app (signed with the FitMesh release key) for Google Play and sideloading.
#   scripts/build_release.sh   -> dist/FitMesh-<version>.aab (upload to Play) + dist/FitMesh-<version>.apk
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
[ -f android/keystore.properties ] || { echo "Missing android/keystore.properties (restore from your secrets backup)" >&2; exit 1; }
(cd android && ./gradlew :app:bundleRelease :app:assembleRelease --console=plain -q)
VER=$("$ANDROID_HOME/build-tools/35.0.0/aapt" dump badging android/app/build/outputs/apk/release/app-release.apk | sed -nE "s/.*versionCode='([0-9]+)' versionName='([^']+)'.*/\2-\1/p")
mkdir -p dist
cp android/app/build/outputs/bundle/release/app-release.aab "dist/FitMesh-$VER.aab"
cp android/app/build/outputs/apk/release/app-release.apk "dist/FitMesh-$VER.apk"
if "$ANDROID_HOME/build-tools/35.0.0/aapt" dump permissions "dist/FitMesh-$VER.apk" | grep -qE "WRITE_(STEPS|SLEEP)"; then
  echo "release APK must not request Health Connect WRITE permissions" >&2; exit 1
fi
"$ANDROID_HOME/build-tools/35.0.0/apksigner" verify --print-certs "dist/FitMesh-$VER.apk" | grep -m1 "SHA-256"
echo "Play upload:  dist/FitMesh-$VER.aab"
echo "Sideload APK: dist/FitMesh-$VER.apk"
