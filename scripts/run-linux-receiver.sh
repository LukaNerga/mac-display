#!/bin/bash
# On Linux: runs the installed package, or a local build.
command -v macdisplay-receiver > /dev/null && exec macdisplay-receiver "$@"
B="$(dirname "$0")/../build/receiver-linux-$(dpkg --print-architecture 2> /dev/null)/macdisplay-receiver"
[ -x "$B" ] && exec "$B" "$@"
echo "Install dist/macdisplay-receiver_1.0.0_*.deb first: sudo apt install ./macdisplay-receiver_1.0.0_amd64.deb"; exit 1
