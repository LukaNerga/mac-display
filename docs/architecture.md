# Architecture

```
MacBook                                                            Other computer
CGVirtualDisplay -> ScreenCaptureKit -> VideoToolbox -> WebRTC ==> reassemble -> decode -> newest frame -> window
VirtualDisplay-     DisplayCapture-     H264Encoder     Peer-      Frame-        Decoder   one-slot        SDL2, or
Manager             Manager                             Connection Assembler               mailbox         the browser
        \_______________ VideoPipeline ________________/
                          HostController  <- SwiftUI app, mdtool
```

## Host (`host-macos`, Swift package)

| Part | Job |
|---|---|
| `CVirtualDisplay` | Objective-C shim around the undocumented classes |
| `VirtualDisplayManager` | create, resize, remove; keeps the display extended and secondary |
| `DisplayCaptureManager` | captures only the virtual display |
| `VideoEncoder` / `H264Encoder` | codec protocol and its hardware H.264 implementation; HEVC or AV1 would be a second one |
| `VideoPipeline` | newest-frame flow, still-screen refinement, bitrate and frame-rate control |
| `PeerConnection`, `ReceiverSession`, `WebServer` | WebRTC, login, browser page and Bonjour |
| `HostController` | the whole host; the app's window and `mdtool` both drive this one class |
| `MacDisplayHost` | SwiftUI window and menu bar item |
| `mdtool` | command line host, test pattern and benchmarks |

## Receiver (`receiver`)

| Part | Job |
|---|---|
| `core/` | C++20, no user interface: discovery, pairing, connection, reassembly, decoding, statistics |
| `app/` | one SDL2 + Dear ImGui window for Linux, macOS and Windows |
| `web/` | browser receiver, served by the host |
| `packaging/` | what differs per system |

The example layout had one folder per operating system. The only platform differences turned out to be the hardware
decoder name, the settings folder and the interface list, so one shared app is simpler. SDL picks Metal, OpenGL or
Direct3D.

## Decisions

- **SwiftPM instead of an .xcodeproj.** Opens in Xcode (`xed host-macos`), builds from scripts, nothing generated to keep in sync.
- **Capture runs only while a receiver is connected**, but the virtual display stays, so windows keep their place during
  a reconnect.
- **The cursor is part of the video.** Simple and always correct. Sending it separately could make it feel faster later.
- **Remote input** would be new messages on the existing `control` channel. No redesign is needed.
