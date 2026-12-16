#!/bin/bash
# make-icon.sh in.svg out.icns: SVG -> icns with tools that ship with macOS.
set -euo pipefail
SVG="$1"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir "$T/i.iconset"
sips -s format png -z 1024 1024 "$SVG" --out "$T/big.png" > /dev/null
for s in 16 32 128 256 512; do
  sips -z $s $s "$T/big.png" --out "$T/i.iconset/icon_${s}x$s.png" > /dev/null
  sips -z $((s*2)) $((s*2)) "$T/big.png" --out "$T/i.iconset/icon_${s}x$s@2x.png" > /dev/null
done
iconutil -c icns "$T/i.iconset" -o "$2"
