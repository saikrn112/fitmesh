#!/usr/bin/env bash
# Build a distributable FitMesh.app (operator dashboard) and a shareable zip.
#   mac/scripts/build_app.sh [--install]      (--install also copies it to ~/Applications)
#
# Config (git-ignored): mac/config.json, see mac/config.example.json. These are public client
# identifiers (Firebase web API key, Google OAuth *desktop* client); security comes from the
# Firestore rules (ADMIN_UID), not from hiding them.
#
# Signing, best available first (override with FITMESH_SIGN_IDENTITY):
#   1. "Developer ID Application": hardened runtime; notarized + stapled if
#      FITMESH_NOTARY_PROFILE names a `xcrun notarytool store-credentials` profile.
#      Opens on any Mac without warnings.
#   2. "Apple Development": stable identity (Keychain sign-in survives rebuilds). Other Macs
#      show an "unidentified developer" prompt on first open (right-click → Open).
#   3. ad-hoc ("-").
set -euo pipefail
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"

MAC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$MAC/.." && pwd)"
DIST="$MAC/dist"
APP="$DIST/FitMesh.app"
VERSION="0.2.0"
CONFIG="$MAC/config.json"

cfg() { # cfg KEY -> value from mac/config.json (empty if missing)
  [ -f "$CONFIG" ] || return 0
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2],""))' "$CONFIG" "$1"
}
PROJECT_ID="$(cfg projectId)"
if [ -z "$PROJECT_ID" ] && [ -f "$ROOT/android/app/google-services.json" ]; then
  PROJECT_ID=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["project_info"]["project_id"])' \
    "$ROOT/android/app/google-services.json")
fi
API_KEY="$(cfg apiKey)"; CLIENT_ID="$(cfg oauthClientId)"; CLIENT_SECRET="$(cfg oauthClientSecret)"
if [ -z "$API_KEY" ] || [ -z "$CLIENT_ID" ] || [ -z "$CLIENT_SECRET" ]; then
  echo "warning: mac/config.json is missing apiKey/oauthClientId/oauthClientSecret; the app will show 'Not configured'." >&2
fi

swift build --package-path "$MAC" -c release --product FitMeshDashboard
BIN="$(swift build --package-path "$MAC" -c release --show-bin-path)/FitMeshDashboard"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FitMesh"
# App icon: drawn by make_icon.swift (same geometry as the Android adaptive icon).
ICON_TMP="$MAC/.build/icon"
swift "$MAC/scripts/make_icon.swift" "$ICON_TMP" >/dev/null
iconutil -c icns "$ICON_TMP/FitMesh.iconset" -o "$APP/Contents/Resources/FitMesh.icns"

# Bundle the participant-safe Android APK so "Add a phone…" can hand it out from any Mac.
APK="$ROOT/android/app/build/outputs/apk/debug/app-debug.apk"
if [ "${FITMESH_SKIP_APK:-0}" != "1" ]; then
  FITMESH_DEVTOOLS=0 "$ROOT/scripts/build.sh" >/dev/null
  if "$ANDROID_HOME/build-tools/35.0.0/aapt" dump permissions "$APK" 2>/dev/null | grep -qE "WRITE_(STEPS|SLEEP)"; then
    echo "refusing to bundle an APK with Health Connect WRITE permissions (dev tools build)" >&2; exit 1
  fi
  cp "$APK" "$APP/Contents/Resources/FitMesh.apk"
  echo "Bundled Android app: $(du -h "$APK" | cut -f1)"
fi

xml() { python3 -c 'import sys,html; print(html.escape(sys.argv[1]))' "$1"; }
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>FitMesh</string>
  <key>CFBundleDisplayName</key><string>FitMesh</string>
  <key>CFBundleIdentifier</key><string>org.fitmesh.dashboard</string>
  <key>CFBundleExecutable</key><string>FitMesh</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>FitMesh</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.healthcare-fitness</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>FitMesh. Private family health sharing.</string>
  <key>FitMeshProjectID</key><string>$(xml "$PROJECT_ID")</string>
  <key>FitMeshAPIKey</key><string>$(xml "$API_KEY")</string>
  <key>FitMeshOAuthClientID</key><string>$(xml "$CLIENT_ID")</string>
  <key>FitMeshOAuthClientSecret</key><string>$(xml "$CLIENT_SECRET")</string>
</dict></plist>
PLIST

# Pick a signing identity.
IDENTITY="${FITMESH_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  ids="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  IDENTITY=$(printf '%s\n' "$ids" | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)
  [ -n "$IDENTITY" ] || IDENTITY=$(printf '%s\n' "$ids" | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"' || true)
  [ -n "$IDENTITY" ] || IDENTITY="-"
fi
SIGN_ARGS=(--force --sign "$IDENTITY" --timestamp=none)
case "$IDENTITY" in "Developer ID Application:"*) SIGN_ARGS=(--force --sign "$IDENTITY" --options runtime --timestamp);; esac
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --strict "$APP"
case "$IDENTITY" in "-") echo "Signed: ad-hoc";; *) echo "Signed: ${IDENTITY%%:*}";; esac

ZIP="$DIST/FitMesh-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
case "$IDENTITY" in
  "Developer ID Application:"*)
    if [ -n "${FITMESH_NOTARY_PROFILE:-}" ]; then
      echo "Notarizing…"
      xcrun notarytool submit "$ZIP" --keychain-profile "$FITMESH_NOTARY_PROFILE" --wait
      xcrun stapler staple "$APP"
      rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
      echo "Notarized and stapled: opens on any Mac without warnings."
    else
      echo "note: set FITMESH_NOTARY_PROFILE to notarize (xcrun notarytool store-credentials)."
    fi;;
  *) echo "note: not Developer ID signed; other Macs will ask to confirm on first open (right-click → Open).";;
esac
echo "Built $APP (project: ${PROJECT_ID:-unset})"
echo "Shareable: $ZIP"

if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/FitMesh.app"
  ditto "$APP" "$HOME/Applications/FitMesh.app"
  echo "Installed to ~/Applications/FitMesh.app"
  echo "Open with: open \"$HOME/Applications/FitMesh.app\""
else
  echo "Open with: open \"$APP\""
fi
