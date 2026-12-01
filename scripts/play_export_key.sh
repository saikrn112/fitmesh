#!/usr/bin/env bash
# Encrypt the FitMesh release key for Play App Signing ("Export and upload a key from Java keystore").
#   scripts/play_export_key.sh /path/to/pepk.jar /path/to/encryption_public_key.pem
# Both files come from Play Console → App signing. Output: dist/fitmesh-play-signing-key.zip (upload it).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
PEPK="${1:?path to pepk.jar}"; ENC="${2:?path to encryption public key}"
P=android/keystore.properties
[ -f "$P" ] || { echo "Missing $P" >&2; exit 1; }
prop() { grep "^$1=" "$P" | cut -d= -f2-; }
mkdir -p dist
OUT="dist/fitmesh-play-signing-key.zip"
# Pass passwords via files (not the command line) so they don't appear in process listings.
TMP="$(mktemp -d)"; chmod 700 "$TMP"; trap 'rm -rf "$TMP"' EXIT
prop storePassword > "$TMP/store"; prop keyPassword > "$TMP/key"
args=(--keystore="android/$(prop storeFile)" --alias="$(prop keyAlias)" --output="$OUT"
      --include-cert --rsa-aes-encryption --encryption-key-path="$ENC")
if java -jar "$PEPK" --help 2>&1 | grep -q -- "--keystore-pass"; then
  java -jar "$PEPK" "${args[@]}" --keystore-pass="file:$TMP/store" --key-pass="file:$TMP/key"
else
  echo "This PEPK version prompts for passwords. Both are the storePassword in $P." >&2
  java -jar "$PEPK" "${args[@]}"
fi
echo "Upload to Play Console → App signing: $OUT"
