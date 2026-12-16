#!/bin/bash
# Builds Mac Display and puts it in /Applications. Pairings, settings and permissions are kept.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-host.sh
DEST="/Applications/Mac Display.app"
if [ -e "$DEST" ] && [ "$(defaults read "$DEST/Contents/Info" CFBundleIdentifier 2> /dev/null)" != local.macdisplay.host ]; then
  echo "$DEST is a different app; not replacing it."; exit 1
fi
osascript -e 'tell application id "local.macdisplay.host" to quit' 2> /dev/null || true
for _ in $(seq 1 50); do pgrep -x MacDisplayHost > /dev/null || break; sleep 0.1; done
rm -rf "$DEST"
mv "dist/Mac Display.app" "$DEST"   # moved, so Spotlight finds only one copy
echo "Installed $DEST"
