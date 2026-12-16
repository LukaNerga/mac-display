import Foundation

/// Capture -> encoder -> peer for one streaming session, always using the newest frame.
final class VideoPipeline: @unchecked Sendable {
    struct Stats { var captureFPS = 0.0, encodeMs = 0.0, sendMs = 0.0, waitMs = 0.0, mbps = 0.0, dropped = 0 }

    private let encoder: VideoEncoder
    private let peer: PeerConnection
    private let queue = DispatchQueue(label: "pipeline", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private let lock = NSLock()
    private var last: CapturedFrame?
    private var refinements = 0
    private var lastKeyframe: Int64 = 0
    private var captured = Meter(), encode = Meter(), send = Meter(), wait = Meter()
    private var since = Clock.nowMicros()
    private let interval: Int64
    private var divisor = 1
    private var lastPushed: Int64 = 0

    init(mode: DisplayMode, bitrate: Int, profile: VideoProfile, peer: PeerConnection) throws {
        encoder = try H264Encoder(mode: mode, bitrate: bitrate, profile: profile)
        self.peer = peer
        interval = Int64(1_000_000 / mode.refreshRate)
        timer = DispatchSource.makeTimerSource(queue: queue)
        encoder.onFrame = { [weak self] f in self?.encoded(f) }
        peer.onKeyframeRequest = { [weak self] in self?.refresh() }
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { [weak self] in self?.refine() }
        timer.resume()
    }

    func push(_ frame: CapturedFrame) {
        let skip = lock.withLock { () -> Bool in
            last = frame  // If this one is skipped and nothing follows, refine() still sends it.
            refinements = 0
            captured.add(0)
            if divisor > 1, frame.receivedTime - lastPushed < Int64(divisor) * interval - interval / 2 { return true }
            lastPushed = frame.receivedTime
            return false
        }
        if !skip { encoder.encode(frame) }
    }

    /// 1 sends every frame, 2 every second frame, and so on.
    func setFrameDivisor(_ d: Int) { lock.withLock { divisor = d } }

    /// A receiver needs a full picture. Re-encode the last frame, since a static screen sends none.
    func refresh() {
        let frame = lock.withLock { () -> CapturedFrame? in
            let now = Clock.nowMicros()
            guard now - lastKeyframe > 100_000 else { return nil }
            lastKeyframe = now
            refinements = 0
            return last
        }
        guard let frame else { return }
        Log.debug("encoder", "keyframe requested")
        encoder.requestKeyframe()
        resend(frame)
    }

    /// When the screen stops changing, send it a few more times: text sharpens to full
    /// quality, and a lost final packet gets noticed and repaired.
    private func refine() {
        let frame = lock.withLock { () -> CapturedFrame? in
            guard let last, refinements < 8, Clock.nowMicros() - last.receivedTime > 60_000 else { return nil }
            refinements += 1
            return last
        }
        if let frame { resend(frame) }
    }

    private func resend(_ f: CapturedFrame) {
        let now = Clock.nowMicros()
        encoder.encode(CapturedFrame(pixelBuffer: f.pixelBuffer, displayTime: now, receivedTime: now))
    }

    private func encoded(_ f: EncodedFrame) {
        let sendMicros = peer.send(f)
        lock.withLock {
            if f.isKeyframe { lastKeyframe = f.encodeEnd }
            encode.add(Double(f.encodeEnd - f.encodeStart) / 1000)
            wait.add(Double(f.encodeStart - f.receivedTime) / 1000)
            send.add(Double(sendMicros) / 1000)
        }
    }

    var isStalled: Bool { encoder.isStalled }
    func setBitrate(_ bps: Int) { encoder.setBitrate(bps) }

    func takeStats() -> Stats {
        let bytes = peer.takeSentBytes(), dropped = encoder.takeDropped()
        return lock.withLock {
            let now = Clock.nowMicros(), seconds = max(0.001, Double(now - since) / 1e6)
            since = now
            return Stats(captureFPS: Double(captured.take().count) / seconds, encodeMs: encode.take().avg, sendMs: send.take().avg,
                         waitMs: wait.take().avg, mbps: Double(bytes) * 8 / seconds / 1e6, dropped: dropped)
        }
    }

    func stop() {
        timer.cancel()
        peer.onKeyframeRequest = nil
        encoder.stop()
    }
}

/// Adapts the bitrate with the same loss thresholds as WebRTC's congestion control: raise it below
/// 2% loss, hold up to 10% (Wi-Fi noise, which retransmission repairs), cut above that. Growing
/// queueing delay always cuts, because it means the link is full.
public struct BitrateController {
    public private(set) var current: Int
    public let ceiling: Int
    private let floor: Int
    private var lastDecrease = -10.0, lastIncrease = 0.0
    private var failedRate: Int?  // Stay below this for a minute instead of probing into it again.

    public init(ceiling: Int) { self.ceiling = ceiling; current = ceiling; floor = min(ceiling, max(1_500_000, ceiling / 8)) }

    /// Returns the new bitrate when it changed. `delay` is queueing delay in ms above the link's best.
    public mutating func update(loss: Double, delay: Double, now: Double) -> Int? {
        let before = current
        if loss > 0.1 || delay > 25 {
            if now - lastDecrease >= 1 {
                failedRate = min(current, now - lastDecrease < 5 ? failedRate ?? current : current)
                let factor = min(delay > 25 ? 0.75 : 1, loss > 0.1 ? 1 - loss / 2 : 1)
                current = max(floor, Int(Double(current) * factor))
                lastDecrease = now
            }
        } else if loss < 0.02, delay < 12, now - lastDecrease > 3, now - lastIncrease >= 1 {
            if now - lastDecrease > 60 { failedRate = nil }
            let limit = failedRate.map { max(current, Int(Double($0) * 0.8)) } ?? ceiling
            current = min(ceiling, limit, Int(Double(current) * 1.1))
            lastIncrease = now
        }
        return current == before ? nil : current
    }
}

/// Sends fewer frames to a receiver that cannot decode them all, so its delay stays short.
public struct FrameRateController {
    public private(set) var divisor = 1
    private let interval: Double  // ms between frames at full rate
    private var slow = 0, calm = 0

    public init(fps: Int) { interval = 1000 / Double(fps) }

    /// `backlog`: how long frames wait for the decoder, `decode`: time per frame, both in ms.
    /// Call once per report. Returns the new divisor when it changed.
    public mutating func update(backlog: Double, decode: Double) -> Int? {
        if backlog > max(25, interval * 1.5) {
            (slow, calm) = (slow + 1, 0)
            if slow >= 2, divisor < 4 { divisor += 1; slow = 0; return divisor }
        } else if divisor > 1, backlog < 8, decode < 0.6 * interval * Double(divisor - 1) {
            (slow, calm) = (0, calm + 1)
            if calm >= 8 { divisor -= 1; calm = 0; return divisor }
        } else { (slow, calm) = (0, 0) }
        return nil
    }
}
