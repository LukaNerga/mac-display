import CRtc
import Foundation

/// Routes libdatachannel's C callbacks to Swift closures, keyed by object id.
/// Closures run on libdatachannel's threads.
enum Rtc {
    struct Handlers {
        var onOpen: (() -> Void)?
        var onClosed: (() -> Void)?
        var onMessage: ((Data) -> Void)?
        var onState: ((rtcState) -> Void)?
        var onGathered: (() -> Void)?
        var onKeyframeRequest: (() -> Void)?
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var table: [Int32: Handlers] = [:]
    nonisolated(unsafe) static var onClient: ((Int32) -> Void)?

    private static func get(_ id: Int32) -> Handlers? { lock.withLock { table[id] } }

    static func setUp() {
        rtcInitLogger(Log.verbose ? RTC_LOG_WARNING : RTC_LOG_ERROR) { _, text in
            if let text { Log.debug("rtc", String(cString: text)) }
        }
    }

    /// Channels, tracks and sockets.
    static func listen(_ id: Int32, _ h: Handlers) {
        lock.withLock { table[id] = h }
        rtcSetOpenCallback(id) { id, _ in Rtc.get(id)?.onOpen?() }
        rtcSetClosedCallback(id) { id, _ in Rtc.get(id)?.onClosed?() }
        rtcSetMessageCallback(id) { id, data, size, _ in
            guard let data, let handler = Rtc.get(id)?.onMessage else { return }
            // A negative size means a null-terminated text message.
            handler(Data(bytes: data, count: size >= 0 ? Int(size) : strlen(data)))
        }
    }

    static func listenPeer(_ pc: Int32, _ h: Handlers) {
        lock.withLock { table[pc] = h }
        rtcSetStateChangeCallback(pc) { id, state, _ in Rtc.get(id)?.onState?(state) }
        rtcSetGatheringStateChangeCallback(pc) { id, state, _ in
            if state == RTC_GATHERING_COMPLETE { Rtc.get(id)?.onGathered?() }
        }
    }

    static func forget(_ ids: [Int32]) { lock.withLock { ids.forEach { table[$0] = nil } } }

    static func keyframeRequested(_ track: Int32) { get(track)?.onKeyframeRequest?() }

    static func string(_ body: (UnsafeMutablePointer<CChar>?, Int32) -> Int32) -> String? {
        let size = body(nil, 0)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard body(&buffer, size) > 0 else { return nil }
        return String(cString: buffer)
    }

    @discardableResult static func send(_ id: Int32, _ object: [String: Any]) -> Bool {
        guard let json = try? JSONSerialization.data(withJSONObject: object) else { return false }
        // Size -1 marks a null-terminated text message.
        return String(decoding: json, as: UTF8.self).withCString { rtcSendMessage(id, $0, -1) } >= 0
    }
}
