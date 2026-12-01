#!/usr/bin/env bash
# Build the debug APK.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
[ -n "${JAVA_HOME:-}" ] || { echo "JAVA_HOME not set and no user-local JDK 17 found" >&2; exit 1; }
[ -f android/app/google-services.json ] || { echo "Missing android/app/google-services.json (download from Firebase console, package org.fitmesh.app)" >&2; exit 1; }
# FITMESH_DEVTOOLS=1 adds synthetic-data tools (developer phones only, never a participant's).
DEVTOOLS_ARG=()
if [ "${FITMESH_DEVTOOLS:-0}" = "1" ]; then DEVTOOLS_ARG=(-Pfitmesh.devtools=true); echo "(dev tools ON: developer phones only)"; fi
(cd android && ./gradlew :app:assembleDebug --console=plain -q ${DEVTOOLS_ARG[@]+"${DEVTOOLS_ARG[@]}"})
echo "built: $FM_APK"
