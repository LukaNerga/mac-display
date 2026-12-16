#!/bin/bash
# make-dmg.sh App.app out.dmg
set -euo pipefail
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp -R "$1" "$T/"; ln -s /Applications "$T/Applications"
hdiutil create -quiet -ov -fs HFS+ -format UDZO -volname "$(basename "$1" .app)" -srcfolder "$T" "$2"
