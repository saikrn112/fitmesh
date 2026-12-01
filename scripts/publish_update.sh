#!/usr/bin/env bash
# Publish a FitMesh update that phones install themselves (they get an "Update ready" notification).
#   scripts/publish_update.sh ["release notes"]
# Builds the release APK (release key), writes version.json (versionCode + SHA-256), and creates a
# GitHub Release with assets FitMesh.apk + version.json. Phones read
#   https://github.com/<owner>/<repo>/releases/latest/download/version.json
# Requires: gh CLI logged in, and the current commit pushed (the tag points at it).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
NOTES="${1:-FitMesh update}"
git diff --quiet && git diff --cached --quiet || { echo "Commit your changes first." >&2; exit 1; }
[ "$(git rev-parse HEAD)" = "$(git rev-parse '@{u}' 2>/dev/null || true)" ] || { echo "Push this commit first (git push)." >&2; exit 1; }
scripts/build_release.sh >/dev/null
APK=$(ls -t dist/FitMesh-*.apk | head -1)
BADGE=$("$ANDROID_HOME/build-tools/35.0.0/aapt" dump badging "$APK")
CODE=$(sed -nE "s/.*versionCode='([0-9]+)'.*/\1/p" <<<"$BADGE"); NAME=$(sed -nE "s/.*versionName='([^']+)'.*/\1/p" <<<"$BADGE")
STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
cp "$APK" "$STAGE/FitMesh.apk"
SHA=$(shasum -a 256 "$STAGE/FitMesh.apk" | cut -d' ' -f1)
printf '{"versionCode": %s, "versionName": "%s", "sha256": "%s"}\n' "$CODE" "$NAME" "$SHA" > "$STAGE/version.json"
gh release create "v$NAME" "$STAGE/FitMesh.apk" "$STAGE/version.json" --title "FitMesh $NAME" --notes "$NOTES" --latest
echo "Published v$NAME (versionCode $CODE). Phones will offer it within ~6 hours of their next sync."
