#!/bin/bash
# Unit and integration tests. Add --browser for Chrome and --linux for the Ubuntu container (needs Docker).
set -uo pipefail
cd "$(dirname "$0")/.."; FAILED=()
step() { echo; echo "=== $1"; shift; "$@" || FAILED+=("$1 ${2:-}"); }
quiet_swift() { (cd host-macos && swift build -c release 2>&1 | grep -E "error|Compiling|complete" | tail -3 && swift test 2>&1 | grep -E "error:|failed|Executed" | tail -3; exit "${PIPESTATUS[0]}"); }
linux() {
  docker build -q -t macdisplay-test:24.04 -f tests/Dockerfile.ubuntu tests > /dev/null || return 1
  host-macos/.build/release/mdtool serve --code 482731 --pattern --seconds 150 --trust "$(mktemp -d)/t.json" > /dev/null 2>&1 & local H=$!
  sleep 2.5
  docker run --rm -v "$PWD:/work" macdisplay-test:24.04 bash /work/tests/linux-window.sh && docker run --rm --cap-add NET_ADMIN -v "$PWD:/work" macdisplay-test:24.04 bash /work/tests/linux-network.sh
  local R=$?; kill $H; wait $H 2> /dev/null; return $R
}
step "Swift unit tests" quiet_swift
step "Browser pairing unit tests" node receiver/web/test.mjs
step "Receiver core unit tests" build/receiver-macos/mdcore-tests
step "Integration: host + native receiver" node tests/integration.mjs
for a in "$@"; do
  [ "$a" = --browser ] && BROWSER_ARGS="--window --seconds 6" step "Integration: host + Chrome" ./scripts/e2e-browser.sh
  [ "$a" = --linux ] && step "Integration: host + packaged Linux receiver" linux
done
echo; if [ ${#FAILED[@]} = 0 ]; then echo "ALL PASSED"; else printf 'FAILED: %s\n' "${FAILED[@]}"; exit 1; fi
