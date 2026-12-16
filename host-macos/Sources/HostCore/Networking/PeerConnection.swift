import CRtc
import Foundation

/// One WebRTC connection: an H.264 track, a reliable control channel and a
/// lossy per-frame timing channel. Never uses STUN/TURN, so it stays on the LAN.
final class PeerConnection: @unchecked Sendable {
    var onControl: (([String: Any]) -> Void)?
    var onState: ((rtcState) -> Void)?
    var onKeyframeRequest: (() -> Void)?

    private let pc: Int32, track: Int32, control: Int32, timing: Int32
    private let lock = NSLock()
    private var closed = false
    private var sentBytes = 0
    private static let payloadType: Int32 = 102, playoutDelayID: UInt8 = 5

    init(profile: VideoProfile) throws {
        var config = rtcConfiguration()
        config.disableAutoNegotiation = true
        config.mtu = 1280
        pc = rtcCreatePeerConnection(&config)
        guard pc >= 0 else { throw DisplayError("Could not create a connection") }

        let ssrc = UInt32.random(in: 1...UInt32.max)
        // Level 5.1 covers 1440p60. Receivers accept any level with asymmetry allowed.
        // Constrained High is a subset of High, the only High variant Chrome matches.
        let profileID = profile == .high ? "640033" : "42e033"
        let media = [
            "m=video 9 UDP/TLS/RTP/SAVPF \(Self.payloadType)", "c=IN IP4 0.0.0.0", "a=mid:video", "a=sendonly",
            "a=rtcp-mux", "a=rtcp-rsize",
            "a=rtpmap:\(Self.payloadType) H264/90000",
            "a=rtcp-fb:\(Self.payloadType) nack", "a=rtcp-fb:\(Self.payloadType) nack pli",
            "a=fmtp:\(Self.payloadType) level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=\(profileID)",
            // Tells the receiver to show each frame immediately instead of smoothing.
            "a=extmap:\(Self.playoutDelayID) http://www.webrtc.org/experiments/rtp-hdrext/playout-delay",
            "a=msid:macdisplay screen", "a=ssrc:\(ssrc) cname:macdisplay", "a=ssrc:\(ssrc) msid:macdisplay screen",
        ].joined(separator: "\r\n") + "\r\n"
        let track = rtcAddTrack(pc, media)
        self.track = track
        guard track >= 0 else { rtcDeletePeerConnection(pc); throw DisplayError("Could not add the video track") }

        "macdisplay".withCString { cname in
            var p = rtcPacketizerInit()
            p.ssrc = ssrc
            p.cname = cname
            p.payloadType = UInt8(Self.payloadType)
            p.clockRate = 90000
            p.sequenceNumber = UInt16.random(in: 0...UInt16.max)
            p.maxFragmentSize = 1180
            p.nalSeparator = RTC_NAL_SEPARATOR_LONG_START_SEQUENCE
            p.playoutDelayId = Self.playoutDelayID
            p.playoutDelayMin = 0
            p.playoutDelayMax = 0
            rtcSetH264Packetizer(track, &p)
        }
        rtcChainRtcpSrReporter(track)
        rtcChainRtcpNackResponder(track, 2048)
        rtcChainPliHandler(track) { id, _ in Rtc.keyframeRequested(id) }

        control = rtcCreateDataChannel(pc, "control")
        var lossy = rtcDataChannelInit()
        lossy.reliability.unordered = true
        lossy.reliability.unreliable = true
        timing = rtcCreateDataChannelEx(pc, "timing", &lossy)

        Rtc.listen(track, .init(onKeyframeRequest: { [weak self] in self?.onKeyframeRequest?() }))
        Rtc.listen(timing, .init())
        Rtc.listen(control, .init(onMessage: { [weak self] data in
            let arrived = Clock.nowMicros()
            guard let self, data.count < 4096,
                  let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            // Answer clock probes right here so they measure the network, not the app.
            if m["t"] as? String == "ping", let sent = m["sent"] as? NSNumber {
                Rtc.send(self.control, ["t": "pong", "sent": sent, "host": arrived])
            }
            self.onControl?(m)
        }))
    }

    /// Returns a complete offer. LAN addresses are gathered immediately, so no trickling is needed.
    func makeOffer() async throws -> String {
        let box = Once()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            box.set { c.resume() }
            Rtc.listenPeer(pc, .init(onState: { [weak self] in self?.onState?($0) }, onGathered: { box.fire() }))
            if rtcSetLocalDescription(pc, "offer") < 0 { box.fire() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { box.fire() }
        }
        guard let sdp = Rtc.string({ rtcGetLocalDescription(self.pc, $0, $1) }) else { throw DisplayError("No local description") }
        return sdp
    }

    func accept(answer: String) -> Bool { rtcSetRemoteDescription(pc, answer, "answer") >= 0 }
    @discardableResult func send(control message: [String: Any]) -> Bool { rtcIsOpen(control) && Rtc.send(control, message) }
    var isReady: Bool { rtcIsOpen(track) && rtcIsOpen(control) }
    var remoteAddress: String? { Rtc.string { rtcGetRemoteAddress(self.pc, $0, $1) } }
    var localAddress: String? { Rtc.string { rtcGetLocalAddress(self.pc, $0, $1) } }

    /// Called from the encoder's thread. Returns how long handing the packets to the network took, in µs.
    func send(_ frame: EncodedFrame) -> Int64 {
        guard lock.withLock({ !closed }), rtcIsOpen(track) else { return 0 }
        let start = Clock.nowMicros()
        let rtp = UInt32(truncatingIfNeeded: frame.receivedTime * 9 / 100)  // 90 kHz
        rtcSetTrackRtpTimestamp(track, rtp)
        // Timing first: it is tiny, and the receiver wants it when the frame appears.
        if rtcIsOpen(timing), rtcGetBufferedAmount(timing) < 4096 {
            Rtc.send(timing, ["rtp": rtp, "cap": frame.receivedTime, "enc0": frame.encodeStart, "enc1": frame.encodeEnd, "key": frame.isKeyframe])
        }
        let result = frame.data.withUnsafeBytes { rtcSendMessage(track, $0.bindMemory(to: CChar.self).baseAddress, Int32($0.count)) }
        if result < 0 { Log.debug("network", "frame not sent (\(result))") }
        lock.withLock { sentBytes += frame.data.count }
        return Clock.nowMicros() - start
    }

    func takeSentBytes() -> Int { lock.withLock { defer { sentBytes = 0 }; return sentBytes } }

    func close() {
        guard lock.withLock({ if closed { return false }; closed = true; return true }) else { return }
        Rtc.forget([pc, track, control, timing])
        // Deleting waits for callbacks, so never do it on a callback's own thread.
        DispatchQueue.global().async { [pc, track, control, timing] in
            rtcClosePeerConnection(pc)
            rtcDeleteDataChannel(control)
            rtcDeleteDataChannel(timing)
            rtcDeleteTrack(track)
            rtcDeletePeerConnection(pc)
        }
    }
}

/// Runs a closure at most once, whichever caller comes first.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?
    func set(_ a: @escaping () -> Void) { lock.withLock { action = a } }
    func fire() { let a = lock.withLock { defer { action = nil }; return action }; a?() }
}
