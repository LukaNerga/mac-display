import CoreMedia
import Foundation
import VideoToolbox

public struct EncodedFrame: Sendable {
    public let data: Data  // Annex B, parameter sets included on keyframes
    public let isKeyframe: Bool
    public let displayTime: Int64
    public let receivedTime: Int64
    public let encodeStart: Int64
    public let encodeEnd: Int64
}

public enum VideoProfile: String, Codable, Sendable { case high, baseline }

/// Codec abstraction: an HEVC or AV1 encoder only has to implement this.
public protocol VideoEncoder: AnyObject {
    var onFrame: ((EncodedFrame) -> Void)? { get set }
    func encode(_ frame: CapturedFrame)
    func requestKeyframe()
    func setBitrate(_ bitsPerSecond: Int)
    func takeDropped() -> Int
    /// The encoder accepted a frame long ago and never finished it.
    var isStalled: Bool { get }
    func stop()
}

/// Hardware H.264. At most one frame is being encoded and at most one waits;
/// a newer frame replaces the waiting one, so lag cannot build up.
public final class H264Encoder: VideoEncoder, @unchecked Sendable {
    public var onFrame: ((EncodedFrame) -> Void)?
    public let isHardware: Bool

    private let session: VTCompressionSession
    /// Every call into VideoToolbox happens here. Submitting a frame from VideoToolbox's own output
    /// callback deadlocks its low-latency rate control, and a blocked call must never freeze the app.
    private let queue = DispatchQueue(label: "encoder", qos: .userInteractive)
    private let lock = NSLock()
    private var busy = false
    private var busySince: Int64 = 0
    private var pending: CapturedFrame?
    private var needsKeyframe = true
    private var dropped = 0
    private var stopped = false
    private var lastPTS: Int64 = 0

    public init(mode: DisplayMode, bitrate: Int, profile: VideoProfile, lowLatencyRateControl: Bool = true) throws {
        var created: VTCompressionSession?
        var spec: [CFString: Any] = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        if lowLatencyRateControl { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
        func make() -> OSStatus {
            VTCompressionSessionCreate(
                allocator: nil, width: Int32(mode.width), height: Int32(mode.height), codecType: kCMVideoCodecType_H264,
                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        }
        var status = make()
        if status != noErr {
            Log.error("encoder", "no hardware encoder (\(status)); trying software")
            spec = [:]
            status = make()
        }
        guard status == noErr, let created else { throw DisplayError("Could not create an H.264 encoder (\(status))") }
        session = created

        // The low-latency encoder is always hardware and does not report this property.
        var hw: Unmanaged<CFBoolean>?
        let hwStatus = withUnsafeMutablePointer(to: &hw) {
            VTSessionCopyProperty(created, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder, allocator: nil, valueOut: $0)
        }
        isHardware = hwStatus == noErr && hw != nil ? CFBooleanGetValue(hw!.takeRetainedValue()) : !spec.isEmpty

        func set(_ key: CFString, _ value: Any) {
            let s = VTSessionSetProperty(created, key: key, value: value as CFTypeRef)
            if s != noErr { Log.debug("encoder", "\(key) not accepted (\(s))") }
        }
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_ProfileLevel, profile == .high
            ? kVTProfileLevel_H264_ConstrainedHigh_AutoLevel : kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, mode.refreshRate)
        // Keyframes are sent on request (new receiver, unrecoverable loss), not on a timer.
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 86_400)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        setBitrate(bitrate)
        VTCompressionSessionPrepareToEncodeFrames(created)
        Log.info("encoder", "H.264 \(profile.rawValue) \(mode.width)x\(mode.height)@\(mode.refreshRate) \(bitrate / 1000) kbps hardware=\(isHardware) lowLatencyRC=\(lowLatencyRateControl)")
    }

    public func setBitrate(_ bps: Int) {
        queue.async { [session] in VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bps as CFNumber) }
    }

    public var isStalled: Bool { lock.withLock { busy && Clock.nowMicros() - busySince > 2_000_000 } }

    public func requestKeyframe() { lock.withLock { needsKeyframe = true } }
    public func takeDropped() -> Int { lock.withLock { defer { dropped = 0 }; return dropped } }

    public func stop() {
        lock.withLock { stopped = true; pending = nil }
        queue.async { [session] in VTCompressionSessionInvalidate(session) }
    }

    public func encode(_ frame: CapturedFrame) {
        lock.lock()
        if stopped { lock.unlock(); return }
        if busy {
            if pending != nil { dropped += 1 }
            pending = frame
            lock.unlock()
            return
        }
        busy = true
        busySince = Clock.nowMicros()
        lock.unlock()
        queue.async { self.submit(frame) }
    }

    private func submit(_ frame: CapturedFrame) {
        if lock.withLock({ stopped }) { return }
        let start = Clock.nowMicros()
        let key = lock.withLock { () -> Bool in
            defer { needsKeyframe = false }
            lastPTS = max(lastPTS + 1, start)
            return needsKeyframe
        }
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: frame.pixelBuffer, presentationTimeStamp: CMTime(value: lastPTS, timescale: 1_000_000),
            duration: .invalid, frameProperties: options, infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            guard let self, !self.lock.withLock({ self.stopped }) else { return }
            if status == noErr, let sample, let (data, isKey) = Self.annexB(sample) {
                self.onFrame?(EncodedFrame(data: data, isKeyframe: isKey, displayTime: frame.displayTime,
                                           receivedTime: frame.receivedTime, encodeStart: start, encodeEnd: Clock.nowMicros()))
            } else {
                if status != noErr { Log.error("encoder", "encoding failed (\(status))") }
                // The encoder skipped this frame; do not lose a requested keyframe with it.
                self.lock.withLock { self.dropped += 1; if key { self.needsKeyframe = true } }
            }
            self.finished()
        }
        if status != noErr {
            Log.error("encoder", "frame rejected (\(status))")
            lock.withLock { needsKeyframe = true }
            finished()
        }
    }

    private func finished() {
        lock.lock()
        guard let next = pending, !stopped else { busy = false; lock.unlock(); return }
        pending = nil
        busySince = Clock.nowMicros()
        lock.unlock()
        queue.async { self.submit(next) }
    }

    /// VideoToolbox gives length-prefixed NAL units; RTP and decoders want start codes.
    static func annexB(_ sample: CMSampleBuffer) -> (Data, Bool)? {
        guard let block = sample.dataBuffer, let format = sample.formatDescription else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = !((attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        var out = Data(capacity: block.dataLength + 256)
        let startCode: [UInt8] = [0, 0, 0, 1]
        if isKey {
            for set in format.parameterSets {
                out.append(contentsOf: startCode)
                out.append(set)
            }
        }
        guard let avcc = try? block.dataBytes() else { return nil }
        avcc.withUnsafeBytes { raw in
            var i = 0
            while i + 4 <= raw.count {
                let n = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self)))
                guard n > 0, i + 4 + n <= raw.count else { break }
                out.append(contentsOf: startCode)
                out.append(contentsOf: raw[(i + 4)..<(i + 4 + n)])
                i += 4 + n
            }
        }
        return (out, isKey)
    }
}
