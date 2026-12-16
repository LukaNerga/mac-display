# Performance

Measured on 2026-12-16 on an Apple M2 MacBook Air. Host and receiver ran **on the same Mac** (the Linux receiver in a
Docker VM), so these numbers contain everything except a real cable or Wi-Fi. Add your network's one-way delay: usually
under 1 ms on Ethernet and 2-10 ms on good 5 GHz Wi-Fi. Real-network results are still to be measured.

Content: scrolling text that changes on every frame, the worst case for desktop work.

## Latency

*Capture to screen* is the app's own statistic. *Draw to receiver* is read from the pixels: the test pattern draws the
current time as a barcode, and the receiver decodes it from the picture it shows. It includes macOS's compositor.

| Receiver | Mode | FPS | Capture to screen | Draw to receiver, median / p95 |
|---|---|---|---|---|
| Native, macOS window | 1080p60 | 60 | **14 ms** | 18 / 21 ms |
| Native, Ubuntu 24.04, X11 window, software decoding and GL | 1080p60 | 60 | **22-25 ms** | 29 / 55 ms |
| Native, Ubuntu 24.04, no window | 1080p60 | 60 | 17 ms (to decoded) | 21 / 24 ms |
| Native, macOS, no window | 1440p60 | 60 | 19-21 ms (to decoded) | |
| Chrome window, macOS | 1080p60 | 57-60 | 40-55 ms | 32 / 36 ms |

On a physical X11 screen, waiting for vsync adds up to one refresh (16 ms at 60 Hz). The test's virtual X server has none.
Chrome's own compositor adds about 30-40 ms, which is why the native receiver is preferred.

Where the time goes at 1080p60: encode 7-8 ms, network and packet handling 2-3 ms, decode 3 ms (VideoToolbox) or 5-6 ms
(software), render 1-2 ms without vsync.

## Load

| Mode | Bitrate with everything moving | Host CPU | macOS receiver CPU |
|---|---|---|---|
| 720p30 | 3-4 Mbps | 9 % of one core | 12 % |
| 1080p60 | 20 Mbps | 13 % | 21 % |
| 1440p60 | 25-35 Mbps | 11 % | 24 % |

Receiver CPU was measured with vsync on. GPU load was not measured (it needs administrator rights). A still screen sends almost nothing.

## Bad networks (Ubuntu receiver, injected with iptables)

| Condition | Result |
|---|---|
| 2 % random loss | 60 fps, full bitrate, 22 ms median, no damaged frames |
| 10 % random loss | 59 fps, 15.5 Mbps, 25 ms median, no damaged frames |
| Link limited to 8 Mbps | settles at 3.6 Mbps, 60 fps, 14 ms after about 3 s of adapting |
| Cut for 6 s | reconnects by itself about 2 s after the network returns |

## What made the difference

- ScreenCaptureKit's `minimumFrameInterval` is **zero**. Asking for exactly 1/60 s delivered 57 fps and added 8 ms.
- VideoToolbox's low-latency rate control, one frame in flight, no B-frames, keyframes only on request.
- VideoToolbox must never be called from its own output callback: under load, its low-latency mode deadlocks. All calls go
  through one queue, and a watchdog replaces an encoder that stops responding.
- No vsync where the system composites windows anyway (macOS, Wayland, Windows): 34 ms became 14 ms.
- The decoder uses slice threads. Frame threads would add one frame of delay each.

Repeat the measurements: `./scripts/test.sh --browser --linux`, or one stage with `host-macos/.build/release/mdtool pipeline`.
