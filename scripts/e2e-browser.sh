#!/bin/bash
# Real host + virtual display + test pattern -> real Chrome. Extra arguments go to mdtool serve.
set -uo pipefail
cd "$(dirname "$0")/.."
DIR=$(mktemp -d); SECS=${SECS:-8}
LOG="${TMPDIR:-/tmp}/macdisplay-host.log"
MACDISPLAY_DEBUG=1 host-macos/.build/release/mdtool serve --code 482731 --pattern --seconds $((SECS + 45)) --trust "$DIR/trust.json" "$@" > "$LOG" 2>&1 &
HOST=$!
trap 'kill $HOST 2>/dev/null; wait $HOST 2>/dev/null; rm -rf "$DIR"' EXIT
sleep 2.5
node tests/browser.mjs --seconds "$SECS" ${BROWSER_ARGS:-}; RESULT=$?
grep stats "$LOG" | tail -6 | head -3 | cut -c 1-330
grep -E "ERROR|bitrate" "$LOG" | head -8
exit $RESULT
