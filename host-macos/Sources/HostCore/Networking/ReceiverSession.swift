import CRtc
import Foundation

/// One receiver from first message to disconnect:
/// hello -> offer/answer -> authenticate (token or pairing code) -> ready.
/// No video is sent before authentication succeeds.
@MainActor final class ReceiverSession {
    @MainActor protocol Delegate: AnyObject {
        var hostName: String { get }
        var trust: TrustStore { get }
        var acceptsTrusted: Bool { get }
        var mode: DisplayMode { get }
        func beginPairing(_ s: ReceiverSession) -> Int?
        func endPairing(_ s: ReceiverSession, success: Bool)
        func sessionReady(_ s: ReceiverSession)
        func session(_ s: ReceiverSession, stats: [String: Any])
        func sessionEnded(_ s: ReceiverSession)
    }

    let socket: Int32
    let address: String
    private(set) var id = "", name = "", platform = ""
    private(set) var profile = VideoProfile.baseline
    private(set) var peer: PeerConnection?
    private(set) var authenticated = false
    private(set) var lastHeard = Date()
    private let created = Date()
    private unowned let delegate: Delegate
    private var ended = false
    private var transcript: String?
    private var hostNonce = Pairing.randomHex(16)
    private var receiverNonce = "", offerFingerprint = ""
    private var newToken: String?
    private var pairing: (round: Int, code: Int, theirs: String, nonce: String)?

    init(socket: Int32, address: String, delegate: Delegate) {
        self.socket = socket
        self.address = address
        self.delegate = delegate
        Rtc.listen(socket, .init(onClosed: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.authenticated == false { self?.end("signalling closed") } } }
        }, onMessage: { [weak self] data in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(data) } }
        }))
    }

    /// A person needs time to type the code; an authenticated receiver pings twice a second.
    var isStale: Bool { authenticated ? -lastHeard.timeIntervalSinceNow > 8 : -created.timeIntervalSinceNow > 180 }

    func end(_ reason: String, tell: String? = nil) {
        guard !ended else { return }
        ended = true
        Log.info("connection", "\(name.isEmpty ? address : name) ended: \(reason)")
        if pairing != nil { delegate.endPairing(self, success: false); pairing = nil }
        if let tell {
            // The encrypted channel may already be open before login finishes, but until
            // then the receiver only listens for errors on the signalling socket.
            if authenticated { peer?.send(control: ["t": "bye", "reason": tell]) } else { Rtc.send(socket, ["t": "error", "code": tell, "message": reason]) }
        }
        let peer = self.peer, socket = self.socket
        Rtc.forget([socket])
        // Give the goodbye message a moment to leave.
        DispatchQueue.global().asyncAfter(deadline: .now() + (tell == nil ? 0 : 0.2)) {
            peer?.close()
            rtcDeleteWebSocket(socket)
        }
        delegate.sessionEnded(self)
    }

    private func fail(_ code: String, _ message: String) { end(message, tell: code) }

    private func handle(_ data: Data) {
        guard !ended else { return }
        guard data.count < 65536, let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = m["t"] as? String else {
            return fail("protocol", "malformed message")
        }
        switch type {
        case "hello" where peer == nil: hello(m)
        case "answer" where peer != nil && transcript == nil: answer(m)
        case "auth" where transcript != nil && !authenticated: authenticate(m)
        case "commit" where transcript != nil && !authenticated: commit(m)
        case "reveal" where pairing != nil: reveal(m)
        default: fail("protocol", "unexpected message '\(type.prefix(20))'")
        }
    }

    private func hello(_ m: [String: Any]) {
        guard m["v"] as? Int == 1 else { return fail("version", "This receiver uses a different protocol version.") }
        guard let id = m["id"] as? String, Pairing.isHex(id, bytes: 16), let nonce = m["nonce"] as? String, Pairing.isHex(nonce, bytes: 16) else {
            return fail("protocol", "invalid hello")
        }
        self.id = id
        receiverNonce = nonce
        name = Self.clean(m["name"], fallback: address)
        platform = Self.clean(m["platform"], fallback: "unknown")
        profile = VideoProfile(rawValue: m["profile"] as? String ?? "") ?? .baseline
        Log.info("connection", "hello from \(name) (\(platform)) at \(address)")
        do {
            let p = try PeerConnection(profile: profile)
            peer = p
            p.onControl = { [weak self] m in DispatchQueue.main.async { MainActor.assumeIsolated { self?.control(m) } } }
            p.onState = { [weak self] state in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if state == RTC_DISCONNECTED || state == RTC_FAILED || state == RTC_CLOSED { self?.end("connection lost") }
                } }
            }
        } catch { return fail("internal", error.localizedDescription) }
        Task { [weak self] in
            guard let self, let sdp = try? await self.peer?.makeOffer(), !self.ended, let print = Pairing.fingerprint(sdp: sdp) else {
                self?.fail("internal", "could not create an offer")
                return
            }
            self.offerFingerprint = print
            let mode = self.delegate.mode
            Rtc.send(self.socket, ["t": "hello", "v": 1, "id": self.delegate.trust.hostID, "name": self.delegate.hostName, "nonce": self.hostNonce,
                                   "known": self.delegate.acceptsTrusted && self.delegate.trust.device(self.id) != nil, "sdp": sdp,
                                   "width": mode.width, "height": mode.height, "fps": mode.refreshRate])
        }
    }

    private func answer(_ m: [String: Any]) {
        guard let sdp = m["sdp"] as? String, let theirs = Pairing.fingerprint(sdp: sdp), peer!.accept(answer: sdp) else {
            return fail("protocol", "invalid answer")
        }
        transcript = Pairing.transcript(hostID: delegate.trust.hostID, receiverID: id, hostFingerprint: offerFingerprint,
                                        receiverFingerprint: theirs, hostNonce: hostNonce, receiverNonce: receiverNonce)
    }

    private func authenticate(_ m: [String: Any]) {
        guard delegate.acceptsTrusted, let device = delegate.trust.device(id), let proof = m["proof"] as? String,
              Pairing.equal(proof, Pairing.proof(token: device.token, transcript: transcript!, role: "receiver")) else {
            return fail("not-trusted", "This device is no longer paired.")
        }
        authenticated = true
        lastHeard = Date()
        Log.info("pairing", "\(name) authenticated as a trusted device")
        Rtc.send(socket, ["t": "ok", "proof": Pairing.proof(token: device.token, transcript: transcript!, role: "host")])
    }

    private func commit(_ m: [String: Any]) {
        guard let round = m["i"] as? Int, let theirs = m["c"] as? String, Pairing.isHex(theirs, bytes: 32) else { return fail("protocol", "invalid commitment") }
        if pairing == nil, round == 0 {
            guard let code = delegate.beginPairing(self) else { return fail("busy", "Another device is pairing. Try again.") }
            pairing = (0, code, "", "")
        }
        guard pairing?.round == round, pairing?.theirs == "" else { return fail("protocol", "pairing out of order") }
        pairing!.theirs = theirs
        pairing!.nonce = Pairing.randomHex(16)
        Rtc.send(socket, ["t": "commit", "i": round, "c": Pairing.commitment(nonce: pairing!.nonce, transcript: transcript!, role: "host", round: round, code: pairing!.code)])
    }

    private func reveal(_ m: [String: Any]) {
        let p = pairing!
        guard m["i"] as? Int == p.round, p.theirs != "", let nonce = m["n"] as? String, Pairing.isHex(nonce, bytes: 16) else { return fail("protocol", "invalid reveal") }
        guard Pairing.equal(p.theirs, Pairing.commitment(nonce: nonce, transcript: transcript!, role: "receiver", round: p.round, code: p.code)) else {
            return fail("bad-code", "Wrong pairing code. The Mac now shows a new one.")
        }
        Rtc.send(socket, ["t": "reveal", "i": p.round, "n": p.nonce])
        if p.round + 1 < Pairing.rounds {
            pairing = (p.round + 1, p.code, "", "")
        } else {
            pairing = nil
            authenticated = true
            lastHeard = Date()
            newToken = Pairing.randomHex(32)
            delegate.endPairing(self, success: true)
            Log.info("pairing", "\(name) paired")
            Rtc.send(socket, ["t": "ok"])
        }
    }

    private func control(_ m: [String: Any]) {
        guard authenticated, !ended else { return }
        lastHeard = Date()
        switch m["t"] as? String {
        case "ready":
            if let token = newToken {
                // Sent only over the encrypted channel whose certificates were just authenticated.
                delegate.trust.trust(TrustedDevice(id: id, name: name, platform: platform, token: token, paired: Date()))
                peer?.send(control: ["t": "token", "token": token])
                newToken = nil
            }
            delegate.sessionReady(self)
        case "stats": delegate.session(self, stats: m)
        case "bye": end("receiver disconnected")
        default: break
        }
    }

    /// Names come from the network: keep them short and printable.
    private static func clean(_ value: Any?, fallback: String) -> String {
        let s = ((value as? String) ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let t = String(String.UnicodeScalarView(s)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? fallback : String(t.prefix(64))
    }
}
