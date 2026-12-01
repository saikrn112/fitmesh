#!/usr/bin/env bash
# Back up FitMesh's git-ignored secrets into ONE AES-256 encrypted disk image.
#   scripts/backup_secrets.sh [DEST_DIR]     (or set FITMESH_SECRETS_BACKUP_DIR; default ~/Documents/FitMesh-backups)
# Point it at a synced folder (iCloud/Google Drive) so the backup survives losing this Mac.
# hdiutil asks YOU for the password (it's never stored by this script). Keep that password in
# your password manager: without it the backup is unrecoverable.
#
# Contents:
#   android/app/google-services.json   Firebase Android config
#   mac/config.json                    Mac dashboard sign-in config
#   ~/.android/debug.keystore          Android signing key. Losing it forces an uninstall on the
#                                      phone, which means a new device identity.
#   android/fitmesh-release.jks + keystore.properties   RELEASE signing key + password (Play app
#                                      signing key). Losing it means no more updates to installed phones.
#   ~/Downloads/client_secret_*.json   Google OAuth Desktop client (if still there)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
DEST="${1:-${FITMESH_SECRETS_BACKUP_DIR:-$HOME/Documents/FitMesh-backups}}"
STAMP="$(date +%Y%m%d-%H%M)"
OUT="$DEST/FitMesh-secrets-$STAMP.dmg"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/fitmesh-secrets.XXXXXX")"
chmod 700 "$STAGE"
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT

added=0
add() { # add SRC DEST_NAME
  if [ -f "$1" ]; then mkdir -p "$(dirname "$STAGE/$2")"; cp -p "$1" "$STAGE/$2"; echo "  + $2"; added=$((added+1))
  else echo "  - missing: $1" >&2; fi
}
echo "Packing:"
add "$ROOT/android/app/google-services.json" "android/app/google-services.json"
add "$ROOT/mac/config.json" "mac/config.json"
add "$HOME/.android/debug.keystore" "home/.android/debug.keystore"
add "$ROOT/android/fitmesh-release.jks" "android/fitmesh-release.jks"
add "$ROOT/android/keystore.properties" "android/keystore.properties"
for f in "$HOME"/Downloads/client_secret_*.apps.googleusercontent.com.json; do
  [ -e "$f" ] && add "$f" "oauth/$(basename "$f")"
done
[ "$added" -gt 0 ] || { echo "Nothing to back up." >&2; exit 1; }

{
  echo "FitMesh secrets backup, $STAMP"
  echo "Commit: $(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo '?')"
  echo
  echo "Restore on a new Mac (after cloning the repo):"
  echo "  scripts/restore_secrets.sh /path/to/FitMesh-secrets-$STAMP.dmg"
  echo "or by hand:"
  echo "  android/app/google-services.json -> <repo>/android/app/"
  echo "  mac/config.json                  -> <repo>/mac/"
  echo "  home/.android/debug.keystore     -> ~/.android/debug.keystore"
  echo
  echo "Debug keystore SHA-1 (must match the Firebase Android app):"
  if [ -f "$STAGE/home/.android/debug.keystore" ] && command -v keytool >/dev/null; then
    keytool -list -v -keystore "$STAGE/home/.android/debug.keystore" -storepass android -alias androiddebugkey 2>/dev/null | grep -E "SHA1:" || true
  fi
} > "$STAGE/README.txt"

mkdir -p "$DEST"
echo
echo "Creating encrypted image. hdiutil will ask you to choose a password (twice)."
hdiutil create -quiet -srcfolder "$STAGE" -volname "FitMesh-secrets" -fs APFS \
  -format UDZO -encryption AES-256 "$OUT"
chmod 600 "$OUT"
echo
echo "Saved: $OUT"
echo "Store the password in your password manager. Test a restore with:"
echo "  hdiutil attach \"$OUT\""
