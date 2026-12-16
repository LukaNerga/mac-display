import CoreGraphics
import CVirtualDisplay
import Foundation

public struct DisplayMode: Equatable, Hashable, Codable, Sendable {
    public var width: Int
    public var height: Int
    public var refreshRate: Int

    public init(_ width: Int, _ height: Int, _ refreshRate: Int) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
    }

    public static let resolutions = [(1280, 720), (1920, 1080), (2560, 1440)]
    public static let refreshRates = [30, 60]
    public var isSupported: Bool {
        Self.resolutions.contains { $0 == (width, height) } && Self.refreshRates.contains(refreshRate)
    }
}

public struct DisplayError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// Owns the virtual monitor. Everything that touches the undocumented API is
/// behind this class, so another implementation can replace it.
/// The display exists only while this process does: macOS removes it on exit or crash.
@MainActor
public final class VirtualDisplayManager {
    public private(set) var mode: DisplayMode?
    public var displayID: CGDirectDisplayID? { display?.displayID }
    /// Called when macOS removes the display without us asking.
    public var onTerminated: (() -> Void)?

    private var display: VDDisplay?

    public init() {}

    public static var isSupported: Bool { VDDisplay.isSupported() }

    public func create(mode: DisplayMode, name: String = "Mac Display", serial: UInt32 = 1) async throws {
        guard mode.isSupported else { throw DisplayError("Unsupported mode \(mode)") }
        if display != nil { return try await change(mode: mode) }

        let previousMain = CGMainDisplayID()
        let created = try VDDisplay(
            name: name, serialNumber: serial, maxWidth: 2560, maxHeight: 1440,
            onTerminated: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.display != nil else { return }
                    Log.error("display", "macOS removed the virtual display")
                    self.display = nil
                    self.mode = nil
                    self.onTerminated?()
                }
            })
        display = created
        do {
            try created.applyWidth(UInt32(mode.width), height: UInt32(mode.height), refreshRate: Double(mode.refreshRate))
            self.mode = mode
            try await waitForMode(mode)
            try await keepAsExtendedSecondary(previousMain: previousMain)
        } catch {
            remove()
            throw error
        }
        Log.info("display", "created virtual display \(created.displayID) \(mode.width)x\(mode.height)@\(mode.refreshRate)")
    }

    public func change(mode: DisplayMode) async throws {
        guard mode.isSupported else { throw DisplayError("Unsupported mode \(mode)") }
        guard let display else { throw DisplayError("No virtual display") }
        guard mode != self.mode else { return }
        try display.applyWidth(UInt32(mode.width), height: UInt32(mode.height), refreshRate: Double(mode.refreshRate))
        self.mode = mode
        try await waitForMode(mode)
        Log.info("display", "mode changed to \(mode.width)x\(mode.height)@\(mode.refreshRate)")
    }

    public func remove() {
        guard let id = displayID else { return }
        display = nil  // Releasing the object is what removes the display.
        mode = nil
        Log.info("display", "removed virtual display \(id)")
    }

    /// A larger display also offers scaled modes, and macOS keeps the previous
    /// resolution when it is still on that list. So select the exact mode ourselves.
    private func waitForMode(_ mode: DisplayMode) async throws {
        guard let id = displayID else { throw DisplayError("No virtual display") }
        func matches(_ m: CGDisplayMode) -> Bool {
            m.width == mode.width && m.height == mode.height && m.pixelWidth == mode.width
                && Int(m.refreshRate.rounded()) == mode.refreshRate
        }
        for attempt in 0..<100 {
            if Self.onlineDisplays().contains(id) {
                if let current = CGDisplayCopyDisplayMode(id), matches(current) { return }
                let all = CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode] ?? []
                if attempt % 5 == 4, let target = all.first(where: matches) {
                    Log.debug("display", "selecting mode explicitly")
                    try? Self.configure { CGConfigureDisplayWithDisplayMode($0, id, target, nil) }
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw DisplayError("macOS did not switch the virtual display to \(mode.width)x\(mode.height)@\(mode.refreshRate) within 5 seconds")
    }

    /// Never leave the user with an invisible main display, and never mirror.
    /// Runs only at creation; later changes in System Settings are respected.
    private func keepAsExtendedSecondary(previousMain: CGDirectDisplayID) async throws {
        guard let id = displayID else { return }
        // macOS restores a remembered arrangement shortly after the display appears.
        try await Task.sleep(for: .milliseconds(500))
        let others = Self.onlineDisplays().filter { $0 != id }
        if CGDisplayIsInMirrorSet(id) != 0 {
            Log.info("display", "macOS mirrored the new display; switching to extended")
            try Self.configure { config in
                CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay)
                for other in others where CGDisplayMirrorsDisplay(other) == id {
                    CGConfigureDisplayMirrorOfDisplay(config, other, kCGNullDirectDisplay)
                }
            }
        }
        guard CGDisplayIsMain(id) != 0, !others.isEmpty else { return }
        let main = others.contains(previousMain) ? previousMain : (others.first { CGDisplayIsBuiltin($0) != 0 } ?? others[0])
        Log.info("display", "virtual display became main; restoring display \(main)")
        // The display at (0,0) is the main one, so shift everything by its origin.
        let origin = CGDisplayBounds(main).origin
        try Self.configure { config in
            for d in others + [id] {
                let o = CGDisplayBounds(d).origin
                CGConfigureDisplayOrigin(config, d, Int32(o.x - origin.x), Int32(o.y - origin.y))
            }
        }
    }

    private static func configure(_ body: (CGDisplayConfigRef) -> Void) throws {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else {
            throw DisplayError("Could not change the display arrangement")
        }
        body(config)
        let result = CGCompleteDisplayConfiguration(config, .forSession)
        guard result == .success else { throw DisplayError("Display arrangement failed (\(result.rawValue))") }
    }

    public nonisolated static func onlineDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(32, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }
}
