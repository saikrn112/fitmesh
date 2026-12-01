#!/usr/bin/env bash
# Restore FitMesh secrets from an encrypted backup made by scripts/backup_secrets.sh.
#   scripts/restore_secrets.sh FitMesh-secrets-YYYYMMDD-HHMM.dmg [--force]
# Never overwrites existing files unless --force is given (a different debug keystore would
# break in-place updates on the phones).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
DMG="${1:?usage: $0 FitMesh-secrets-….dmg [--force]}"
FORCE="${2:-}"

MNT="$(mktemp -d "${TMPDIR:-/tmp}/fitmesh-restore.XXXXXX")"
echo "Mounting (hdiutil will ask for the backup password)…"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MNT" "$DMG"
trap 'hdiutil detach -quiet "$MNT" || true; rmdir "$MNT" 2>/dev/null || true' EXIT

put() { # put SRC_IN_IMAGE DEST
  local src="$MNT/$1" dst="$2"
  [ -f "$src" ] || { echo "  - not in backup: $1"; return; }
  if [ -e "$dst" ] && [ "$FORCE" != "--force" ]; then
    if cmp -s "$src" "$dst"; then echo "  = already in place: $dst"; else echo "  ! exists and differs (use --force): $dst"; fi
    return
  fi
  mkdir -p "$(dirname "$dst")"; cp -p "$src" "$dst"; chmod 600 "$dst"; echo "  + restored: $dst"
}
put "android/app/google-services.json" "$ROOT/android/app/google-services.json"
put "mac/config.json" "$ROOT/mac/config.json"
put "home/.android/debug.keystore" "$HOME/.android/debug.keystore"
put "android/fitmesh-release.jks" "$ROOT/android/fitmesh-release.jks"
put "android/keystore.properties" "$ROOT/android/keystore.properties"
echo "Done. OAuth client files (if any) stay in the image under oauth/."
