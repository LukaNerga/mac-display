# Security

## What is protected

- Nobody sees the screen without pairing. Until then the host sends no video at all.
- Video and control data are always encrypted (DTLS-SRTP, DTLS-SCTP).
- Nothing leaves the local network: no account, cloud service, telemetry or STUN server.

## Pairing

The Mac shows a 6-digit code. A 6-digit code must never be sent or hashed directly, because an eavesdropper could try all
million values in a moment. MacDisplay uses the passkey method known from Bluetooth LE Secure Connections:

1. Both sides compute a transcript: SHA-256 over both device ids, both nonces and **both DTLS certificate fingerprints**.
2. For each of the 20 bits of the code, both sides first send a commitment
   `HMAC(nonce, transcript | role | round | bit)`, then reveal the nonce. Each checks the other's commitment.
3. Any mismatch stops the pairing, and the Mac immediately shows a **new code**.

An attacker in the middle has a different certificate, so the transcripts differ and nothing matches. Guessing blindly
succeeds once in about a million tries, and every try uses up the code. Only one pairing runs at a time, for at most 10 s.

After pairing, the host sends a random 256-bit token through the encrypted channel. Later connections prove knowledge of it
with an HMAC over the new transcript, in both directions, so a fake Mac is detected too.

## Where secrets are

| | |
|---|---|
| Host | `~/Library/Application Support/MacDisplayHost/trusted-devices.json` (mode 600) |
| Linux receiver | `~/.config/macdisplay/receiver.json` (mode 600) |
| macOS receiver | `~/Library/Application Support/MacDisplayReceiver/receiver.json` (mode 600) |
| Browser | `localStorage` of the host's address |

Use *Forget* in the Mac's window to revoke a device. Tokens are never logged.

## Known limits

- **The browser receiver's page is loaded over plain HTTP.** Someone who can alter traffic on your LAN could change that
  page. The native receiver does not have this problem. Use it on networks you do not trust.
- If someone interferes while you pair and you retype the same code after a failure, each retry reveals a bit or two of it
  to them. If pairing fails repeatedly for no reason, stop the display and start it again for a new code.
- Anyone on the LAN can see that a host exists, its name and its resolution.
- The app is signed with a local certificate, not notarized by Apple.
