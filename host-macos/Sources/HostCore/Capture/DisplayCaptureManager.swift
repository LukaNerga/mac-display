import CoreMedia
import Foundation
import ScreenCaptureKit

public struct CapturedFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    /// When WindowServer put the frame on the display.
    public let displayTime: Int64
    public let receivedTime: Int64
}

/// Captures exactly one display: the virtual one.
/// ScreenCaptureKit only sends a frame when the screen content changes.
public final class DisplayCaptureManager: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Called on the capture queue.
    public var onFrame: ((CapturedFrame) -> Void)?
    /// Called when macOS stops the stream; the owner decides when to restart.
    public var onStopped: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "capture", qos: .userInteractive)
    private var stream: SCStream?

    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }
    @discardableResult public static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    public func start(displayID: CGDirectDisplayID, mode: DisplayMode) async throws {
        await stop()
        let display = try await Self.find(displayID)
        let config = SCStreamConfiguration()
        config.width = mode.width
        config.height = mode.height
        // No software limit: the virtual display's refresh rate is the limit. Asking for
        // exactly 1/60 s loses frames and adds about 8 ms (see docs/performance.md).
        config.minimumFrameInterval = .zero
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = true
        config.queueDepth = 5  // Surfaces in the pool, not a delay: we always take the newest.
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
        Log.info("capture", "started on display \(displayID) at \(mode.width)x\(mode.height)@\(mode.refreshRate)")
    }

    public func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
        Log.info("capture", "stopped")
    }

    /// A new display can take a moment to show up in ScreenCaptureKit.
    private static func find(_ id: CGDirectDisplayID) async throws -> SCDisplay {
        for _ in 0..<20 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if let d = content.displays.first(where: { $0.displayID == id }) { return d }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw DisplayError("ScreenCaptureKit cannot see display \(id)")
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue
        else { return }
        onFrame?(CapturedFrame(pixelBuffer: pixels, displayTime: Clock.micros(sample.presentationTimeStamp), receivedTime: Clock.nowMicros()))
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard stream === self.stream else { return }
        self.stream = nil
        Log.error("capture", "macOS stopped the capture: \(error.localizedDescription)")
        onStopped?(error)
    }
}
