#!/usr/bin/env bash
# Build the debug APK.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
[ -n "${JAVA_HOME:-}" ] || { echo "JAVA_HOME not set and no user-local JDK 17 found" >&2; exit 1; }
[ -f android/app/google-services.json ] || { echo "Missing android/app/google-services.json (download from Firebase console, package org.fitmesh.app)" >&2; exit 1; }
(cd android && ./gradlew :app:assembleDebug --console=plain -q)
echo "built: $FM_APK"
