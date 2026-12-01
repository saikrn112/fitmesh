#!/usr/bin/env bash
# Build "FitMesh.app" (operator dashboard): compile release, stage a bundle, ad-hoc codesign.
#   mac/scripts/build_app.sh [--install]   (--install copies it to ~/Applications)
# The Firebase project id is baked into Info.plist from android/app/google-services.json
# (not committed); it can be changed later in the app's Settings.
set -euo pipefail

MAC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$MAC/.." && pwd)"
APP="$MAC/dist/FitMesh.app"

PROJECT_ID=""
if [ -f "$ROOT/android/app/google-services.json" ]; then
  PROJECT_ID=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["project_info"]["project_id"])' \
    "$ROOT/android/app/google-services.json")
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
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>FitMeshProjectID</key><string>${PROJECT_ID}</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP (project: ${PROJECT_ID:-unset})"

if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/FitMesh.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Installed to ~/Applications/FitMesh.app"
  echo "Open with: open \"$HOME/Applications/FitMesh.app\""
else
  echo "Open with: open \"$APP\""
fi
