import AppKit
import CoreVideo
import HostCore

/// Fills a display with scrolling text and a 40-cell barcode holding the time it was drawn
/// (units of 100 µs on the host clock). Anything that sees the pixels can compute true latency.
@MainActor final class TestPattern {
    nonisolated static let cell = 16, bits = 40
    private let window: NSWindow
    private var cells: [CALayer] = []
    private let text = CATextLayer()
    private var timer: DispatchSourceTimer?
    private var tick = 0

    init(displayID: CGDirectDisplayID) async throws {
        var screen: NSScreen?
        for _ in 0..<40 where screen == nil {
            screen = NSScreen.screens.first { ($0.deviceDescription[.init("NSScreenNumber")] as? UInt32) == displayID }
            if screen == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        guard let screen else { throw DisplayError("No screen for display \(displayID)") }
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer!.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        window.contentView = view
        let h = screen.frame.height
        text.string = (0..<200).map { "\($0)  func render(frame: Int) -> Bool { return frame % 60 == 0 }  // The quick brown fox 0123456789" }.joined(separator: "\n")
        text.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        text.fontSize = 13
        text.foregroundColor = NSColor(red: 0.6, green: 0.9, blue: 0.6, alpha: 1).cgColor
        text.frame = CGRect(x: 40, y: h - 3500, width: 1100, height: 3400)
        view.layer!.addSublayer(text)
        for i in 0..<Self.bits {
            let c = CALayer()
            c.frame = CGRect(x: CGFloat(i * Self.cell), y: h - CGFloat(Self.cell), width: CGFloat(Self.cell), height: CGFloat(Self.cell))
            view.layer!.addSublayer(c)
            cells.append(c)
        }
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()
        // Draw at 250 Hz, faster than any display mode, so every composited frame has new
        // content. A display link ticks right at the compositor deadline and misses some.
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer!.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .nanoseconds(0))
        timer!.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.step() } }
        timer!.resume()
    }

    func close() { timer?.cancel(); window.close() }

    private func step() {
        tick += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let value = UInt32(truncatingIfNeeded: Clock.nowMicros() / 100)
        let sum = UInt8(truncatingIfNeeded: value ^ (value >> 8) ^ (value >> 16) ^ (value >> 24)) ^ 0xA5
        let code = UInt64(value) << 8 | UInt64(sum)
        for i in 0..<Self.bits {
            cells[i].backgroundColor = (code >> UInt64(Self.bits - 1 - i)) & 1 == 1 ? .white : .black
        }
        text.transform = CATransform3DMakeTranslation(0, CGFloat(tick / 4 * 3 % 2000), 0)
        CATransaction.commit()
    }

    /// Returns the draw time in host microseconds, or nil when the barcode is not readable.
    nonisolated static func read(_ buffer: CVPixelBuffer) -> Int64? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let row = base.assumingMemoryBound(to: UInt8.self) + CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * (cell / 2)
        var code: UInt64 = 0
        for i in 0..<bits { code = code << 1 | (row[i * cell + cell / 2] > 125 ? 1 : 0) }
        let value = UInt32(truncatingIfNeeded: code >> 8)
        guard UInt8(truncatingIfNeeded: code) == UInt8(truncatingIfNeeded: value ^ (value >> 8) ^ (value >> 16) ^ (value >> 24)) ^ 0xA5 else { return nil }
        let now = Clock.nowMicros() / 100
        return (now - Int64(UInt32(truncatingIfNeeded: now) &- value)) * 100
    }
}
