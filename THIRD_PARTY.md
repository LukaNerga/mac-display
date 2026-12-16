# Third-party software

MacDisplay's own code is MIT licensed (see LICENSE). It links these libraries, unmodified, at the versions
pinned in `scripts/fetch-deps.sh`, `scripts/build-macos-receiver.sh` and `receiver/packaging/linux/Dockerfile`.

| Library | Used for | License | Source |
|---|---|---|---|
| libdatachannel 0.25.0 | WebRTC transport, signalling socket | MPL-2.0 | github.com/paullouisageneau/libdatachannel |
| libjuice | ICE | MPL-2.0 | github.com/paullouisageneau/libjuice |
| libsrtp | media encryption | BSD-3-Clause | github.com/cisco/libsrtp |
| usrsctp | data channels | BSD-3-Clause | github.com/sctplab/usrsctp |
| plog | logging inside libdatachannel | MIT | github.com/SergiusTheBest/plog |
| nlohmann/json | JSON (receiver) | MIT | github.com/nlohmann/json |
| OpenSSL 3 | DTLS, hashing | Apache-2.0 | openssl.org |
| FFmpeg 7.1.1 (avcodec, avutil only) | H.264 decoding (receiver) | LGPL-2.1-or-later | ffmpeg.org |
| SDL 2.32.8 | window and rendering (receiver) | Zlib | libsdl.org |
| Dear ImGui 1.92.5 | receiver menus | MIT | github.com/ocornut/imgui |
| mjansson/mdns | discovery (receiver) | public domain | github.com/mjansson/mdns |

FFmpeg is built without GPL or non-free parts and linked statically. The build scripts here are everything needed
to relink the receiver against a modified FFmpeg, as the LGPL asks.

No code was copied from BetterDisplay, Deskreen, Sunshine or Moonlight.
