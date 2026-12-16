<p align="center"><img src="host-macos/Resources/AppIcon.svg" width="160" alt=""></p>

# Mac Display

Use another computer as a **real second monitor** for your Mac, over your own Wi-Fi or network cable. Free and open source.

macOS gets an additional, extended display. Drag a window past the edge of the MacBook's screen and it appears on the
other computer. This is not mirroring: the other computer shows a screen of its own.

## Download

**Needs a Mac with Apple Silicon (M1 or later) and macOS 26.** The other computer needs only a browser.

From the [latest release](../../releases/latest):

| File | For |
|---|---|
| `MacDisplay.dmg` | **Your Mac.** Start here. |
| `macdisplay-receiver_1.0.0_amd64.deb` | Optional faster app for an Ubuntu PC (22.04 or later) |
| `macdisplay-receiver_1.0.0_arm64.deb` | The same for Ubuntu on ARM |
| `MacDisplayReceiver.dmg` | Optional faster app when the second computer is also an Apple Silicon Mac |

## Set up

1. Open `MacDisplay.dmg` and drag **Mac Display** into Applications.
2. Open it. macOS says it cannot verify the app, because it is not registered with Apple (that needs a paid account).
   Click **Done**, then open System Settings > Privacy & Security, scroll down and click **Open Anyway**. This is needed once.
3. Allow **Screen Recording** when asked, then reopen the app. Also allow local network access and incoming connections.
4. On the other computer, on the same network, open the address shown in the app, for example `http://192.168.1.31:47800`.
5. Type the 6-digit code from the Mac. This is needed once per computer.
6. Press **F** for fullscreen, and drag a window off the right edge of your Mac's screen.

For the Ubuntu app: `sudo apt install ./macdisplay-receiver_1.0.0_amd64.deb`, then start **Mac Display Receiver**.

## Requirements

| | |
|---|---|
| Mac | Apple Silicon, macOS 26. Tested on an M2 with 26.7.4. |
| Linux receiver | Ubuntu 22.04 or later, X11 or Wayland. A VAAPI driver helps but is not required. |
| Browser receiver | A current browser with WebRTC and H.264. Tested with Chrome, and Firefox on Linux. |
| Network | Both computers on the same LAN. 5 GHz Wi-Fi or Ethernet recommended. No Internet needed. |

## Permissions on the Mac

| Permission | Why |
|---|---|
| Screen & System Audio Recording | Capturing the virtual display. No audio is recorded. |
| Local Network | Reaching the receiver |
| Incoming connections, if the firewall is on | Letting the receiver connect |

No administrator rights, system extension or SIP change is needed.

## Using it

- **Where the screen is:** right of the MacBook at first. Change it in System Settings > Displays > Arrange.
- **Presets:** Performance 720p30, Balanced 1080p30, Smooth 1080p60 (default), LAN Ultra 1440p60. Changes apply live.
- **Receiver keys:** F11 or F fullscreen, Escape leaves it, S statistics.
- **Closing the Mac's window** keeps the display running. Use the menu bar icon to stop or quit.
- **If a receiver disconnects,** your windows stay on the virtual display and it reconnects by itself. Stop the display to
  bring them back to the MacBook.

Scripts can use the receiver from a terminal, for example `macdisplay-receiver --host 192.168.1.31 --fullscreen`. See `--help`.

Connecting two computers with one cable: [docs/direct-ethernet.md](docs/direct-ethernet.md)

## Performance

1080p at 60 fps, 14-25 ms from capture to screen with the native receiver and 40-55 ms in Chrome, at about 20 Mbps while
everything moves. Measured without a real network in between; details and method in [docs/performance.md](docs/performance.md).

## Build

On the Mac, with Xcode and Homebrew (`brew install cmake pkgconf openssl@3`):

```
./scripts/build-host.sh              # dist/Mac Display.app and MacDisplay.dmg
./scripts/build-macos-receiver.sh    # dist/MacDisplayReceiver.app and .dmg
./scripts/build-linux-receiver.sh    # dist/macdisplay-receiver_1.0.0_amd64.deb (needs Docker; add arm64 for ARM)
./scripts/test.sh --browser --linux  # all tests
```

Directly on Ubuntu, without Docker:

```
sudo apt install build-essential cmake git pkg-config libssl-dev libavcodec-dev libavutil-dev libsdl2-dev
./scripts/fetch-deps.sh && cmake -S receiver -B build/receiver && cmake --build build/receiver -j
./build/receiver/macdisplay-receiver
```

Install into Applications: `./scripts/install-host.sh`. Run: `./scripts/run-host.sh` on the Mac, `./scripts/run-linux-receiver.sh` on Linux.

## Security

No video is sent before pairing, everything is encrypted, and nothing leaves your network. The browser page itself is
loaded over plain HTTP, so prefer the native receiver on networks you do not trust. See [docs/security.md](docs/security.md).

## Known limitations

- Creating a display uses an undocumented Apple API. It can break with a macOS update and rules out the App Store.
- The app is not notarized by Apple, so macOS asks for confirmation the first time.
- One receiver at a time. No sound. Keyboard and mouse stay on the Mac.
- No native Windows app yet. Use Chrome or Edge there.
- HDR and Retina scaling are not supported: the display is 1 pixel per point.

What has and has not been tested: [docs/status.md](docs/status.md). Problems: [docs/troubleshooting.md](docs/troubleshooting.md).
More: [architecture](docs/architecture.md), [networking](docs/networking.md), [virtual display](docs/macos-virtual-display.md).

MIT license. Third-party licenses: [THIRD_PARTY.md](THIRD_PARTY.md).
