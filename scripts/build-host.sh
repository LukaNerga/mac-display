#!/bin/bash
# Builds "dist/Mac Display.app" and dist/MacDisplay.dmg. Set SIGN_ID to use your own certificate.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-host-deps.sh
(cd host-macos && swift build -c release)
APP="dist/Mac Display.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
cp host-macos/.build/release/MacDisplayHost "$APP/Contents/MacOS/"
strip -S -x "$APP/Contents/MacOS/MacDisplayHost"
cp host-macos/Resources/Info.plist "$APP/Contents/"
cp receiver/web/{index.html,app.js,pairing.js,style.css} "$APP/Contents/Resources/web/"
cp THIRD_PARTY.md "$APP/Contents/Resources/"
./scripts/make-icon.sh host-macos/Resources/AppIcon.svg "$APP/Contents/Resources/AppIcon.icns"
./scripts/sign.sh "$APP"
./scripts/make-dmg.sh "$APP" dist/MacDisplay.dmg
echo "Built $APP and dist/MacDisplay.dmg"
