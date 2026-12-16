# Troubleshooting

| Problem | Cause and fix |
|---|---|
| "Screen Recording permission is needed" | System Settings > Privacy & Security > Screen & System Audio Recording > turn on Mac Display, then quit and reopen it. |
| macOS refuses to open the app | It is not notarized. If you built it yourself this does not happen. Otherwise: System Settings > Privacy & Security > Open Anyway. |
| The Mac is not in the list | Type the address from the Mac's window. Guest Wi-Fi and "client isolation" block devices from each other. On Ubuntu with ufw on: `sudo ufw allow proto udp from any port 5353`. |
| "The Mac is not answering" | Same network? Is the display started? If the Mac's firewall is on, allow incoming connections for Mac Display. In System Settings > Privacy & Security > Local Network, turn it on. VPNs on either computer can also block the LAN. |
| "Port ... is already in use" or "refused to create the virtual display" | Another copy of the host is running. Quit it. |
| Picture is soft for a moment while moving | Normal at low bitrates; it sharpens when movement stops. Choose Picture quality High. |
| Low FPS on the receiver | Press S for statistics. Decode above 12 ms: install a VAAPI driver (`sudo apt install va-driver-all`) or use 1080p30. Network high: use Ethernet or 5 GHz Wi-Fi. |
| Text looks blurry on Linux | Use the receiver screen's own resolution, or on fractional scaling start with `SDL_VIDEODRIVER=wayland macdisplay-receiver`. |
| Windows are lost on the virtual display | Stop the display. macOS moves them back to the MacBook. |
| The virtual screen is on the wrong side | System Settings > Displays > Arrange. macOS remembers it. |

Logs: run the host from Terminal with `MACDISPLAY_DEBUG=1 "/Applications/Mac Display.app/Contents/MacOS/MacDisplayHost"`, and the
receiver with `MACDISPLAY_DEBUG=1 macdisplay-receiver`.
