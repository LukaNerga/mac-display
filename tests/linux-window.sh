#!/bin/bash
# In the test container: install the package, pair, stream in a real window, go fullscreen and back.
set -u
HOST=${1:-host.docker.internal}; CODE=${2:-482731}; OUT=/work/build/shots
dpkg -i /work/dist/macdisplay-receiver_1.0.0_$(dpkg --print-architecture).deb > /dev/null || exit 1
Xvfb :9 -screen 0 1920x1080x24 > /dev/null 2>&1 & export DISPLAY=:9; sleep 1; openbox > /dev/null 2>&1 & sleep 1
IP=$(getent ahostsv4 "$HOST" | awk 'NR==1{print $1}')
echo "== headless"; macdisplay-receiver --host "$IP" --code "$CODE" --headless --seconds 8 2>&1 | tail -4
echo "== window"; MACDISPLAY_DEBUG=1 macdisplay-receiver --host "$IP" --seconds 16 --stats > /tmp/r.log 2>&1 & PID=$!
sleep 5; W=$(xdotool search --name "Mac Display Receiver" | tail -1)
size() { xwininfo -id "$W" | awk '/Width|Height/{printf "%s ", $2}'; }
echo "windowed: $(size)"; import -window root $OUT/windowed.png
xdotool windowfocus "$W" key F11; sleep 2.5; echo "after F11: $(size)"; import -window root $OUT/fullscreen.png
xdotool key Escape; sleep 1.5; echo "after Escape: $(size)"
wait $PID; grep -E "window\]|decoder|client|frames|pattern" /tmp/r.log; grep stats /tmp/r.log | tail -2
