# Networking

## Decision: WebRTC media with our own signalling

| | Latency on LAN | Loss handling | Encryption | Browser on plain `http://` |
|---|---|---|---|---|
| **WebRTC (chosen)** | very low | retransmission, keyframe request | always (DTLS-SRTP) | **yes** |
| Custom UDP protocol | very low | write it all ourselves | write it ourselves | no |
| WebSocket + WebCodecs | low, but TCP stalls on loss | TCP | needs TLS | no: WebCodecs needs `https://` |
| WebTransport / QUIC | low | partial | yes | no: needs trusted certificates |
| HLS, RTSP, VNC | high, or no browser | | | |

The deciding fact: a browser allows WebRTC on an address such as `http://192.168.1.31:47800`, while the alternatives need a
trusted certificate, which a computer on a home LAN does not have.

Google's WebRTC library would hide the encoder and its queues. **libdatachannel** gives only the standard transport, so
MacDisplay controls VideoToolbox, frame dropping and bitrate itself, and the same small library serves host and receiver.

## Ports

| Port | Protocol | Use |
|---|---|---|
| 47800 | TCP | Browser receiver (HTTP), advertised in Bonjour |
| 47801 | TCP | Signalling (WebSocket) |
| random | UDP | Encrypted video and control, chosen by ICE |

No STUN or TURN server is configured, so nothing contacts the Internet.

## Protocol, version 1

JSON messages on the signalling socket. `R` is the receiver, `H` the host.

```
R> hello   {v:1, id, name, platform, nonce, profile: "high"|"baseline"}
H> hello   {v:1, id, name, nonce, known, sdp: offer, width, height, fps}
R> answer  {sdp}
      known device:  R> auth {proof}                 H> ok {proof}
      new device:    20 x ( R> commit  H> commit  R> reveal  H> reveal )   H> ok
H> error   {code, message}     codes: protocol version busy bad-code not-trusted timeout internal
```

Then everything moves to the encrypted peer connection:

- **video track**: H.264 (RFC 6184), packetization mode 1, playout-delay extension set to 0.
- **`control` channel** (reliable): `ready`, `token`, `config`, `ping`/`pong`, `stats`, `bye {reason}`.
- **`timing` channel** (unreliable): per frame `{rtp, cap, enc0, enc1, key}`, host clock in microseconds.

The receiver pings twice a second. After 4 s of silence it reconnects; the host drops a receiver after 8 s.
One receiver is active at a time. A new one takes over, and the old one is told not to reconnect.

Nothing in the protocol depends on an operating system.

## Staying fresh instead of smooth

- ScreenCaptureKit delivers a frame only when the screen changes. A still screen costs almost no bandwidth.
- One frame is encoded at a time and at most one waits. A newer frame replaces the waiting one.
- When the screen stops changing, the last frame is sent a few more times, so text sharpens and a lost last packet is noticed.
- The receiver asks for lost packets again right away. After 120 ms it requests a keyframe instead. Damaged frames are never shown.
- The window takes only the newest decoded picture.
- Bitrate: raised below 2% loss, held to 10%, cut above that or when queueing delay grows. A rate that failed is avoided for a minute.
- A receiver that decodes too slowly gets every second (third, fourth) frame until it catches up.

## Discovery

The host advertises `_macdisplay._tcp` with Bonjour. TXT record: `v`, `id`, `sig` (signalling port), `w`, `h`, `fps`.
The native receiver asks on every IPv4 interface and uses the address that answered. If multicast is blocked, type the
address shown in the Mac's window.
