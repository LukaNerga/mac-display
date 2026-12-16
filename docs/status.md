# Status

Last updated 2026-12-16. PASS means it ran and was checked, as noted.

| Item | Status | How it was checked |
|---|---|---|
| Virtual display: create, remove, recreate, 3 resolutions, 30/60 Hz | PASS | `mdtool vdisplay`; seen in system_profiler |
| MacBook stays main, display extended | PASS | integration suite |
| Capture of only the virtual display, 60 fps | PASS | test pattern |
| Hardware H.264: 720p30, 1080p30, 1080p60, 1440p60 | PASS | `mdtool pipeline` |
| Encrypted streaming, pairing, trusted reconnect | PASS | integration suite |
| Host crash, receiver crash, suspend, takeover, live resolution change | PASS | integration suite |
| Packet loss, network cut, limited bandwidth | PASS | Ubuntu container with iptables |
| Linux receiver: window, fullscreen, discovery | PASS | Ubuntu 24.04 arm64 container, X11 |
| Linux .deb installs and streams 1080p60 | PASS | containers: 22.04, 24.04, 26.04 (arm64), 24.04 (amd64, emulated) |
| Mouse pointer moves onto the virtual display and is streamed | PASS | scripted pointer, seen in the received frames |
| Browser receiver, fullscreen | PASS | Chrome 159 on macOS |
| macOS receiver app | PASS | window on this Mac |
| Host app: permission, window, streaming | PASS | app window while streaming to a second computer |
| Second physical computer over Wi-Fi: Firefox on Linux, 1080p | PASS | 52 fps, 16 ms shown by the app |
| Dragging a window onto the other computer | PASS | confirmed by the user |
| Ethernet through a router or switch | NOT TESTED | |
| Direct Ethernet cable | NOT TESTED | |
| Linux hardware decoding (VAAPI), Wayland | NOT TESTED | no GPU in the container |
| Sleep/wake of the Mac | NOT TESTED | restart on wake is implemented |
| Safari, Edge | NOT TESTED | |
| Windows receiver (native) | PLANNED | code has Windows branches, never compiled; use the browser |
| AppImage | PLANNED | the .deb covers Ubuntu 22.04 and later |
