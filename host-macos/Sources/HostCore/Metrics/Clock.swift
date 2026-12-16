import CoreMedia
import Foundation

/// Microseconds on the host's monotonic clock: the same clock ScreenCaptureKit stamps frames with.
public enum Clock {
    public static func nowMicros() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000) }
    public static func micros(_ time: CMTime) -> Int64 { CMTimeConvertScale(time, timescale: 1_000_000, method: .default).value }
}

/// Running average/maximum, reset each time it is read.
public struct Meter {
    private var sum = 0.0, count = 0, peak = 0.0
    public init() {}
    public mutating func add(_ v: Double) { sum += v; count += 1; peak = max(peak, v) }
    public mutating func take() -> (avg: Double, max: Double, count: Int) {
        defer { self = Meter() }
        return (count == 0 ? 0 : sum / Double(count), peak, count)
    }
}
