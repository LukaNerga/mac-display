import AppKit
import CRtc
import ScreenCaptureKit
import SystemConfiguration

public enum Quality: String, Codable, CaseIterable, Sendable {
    case low, balanced, high
    var factor: Double { switch self { case .low: 0.5; case .balanced: 1; case .high: 1.8 } }
}

public struct HostSettings: Codable, Equatable, Sendable {
    public var mode = DisplayMode(1920, 1080, 60)
    public var quality = Quality.balanced
    public var autoStart = true
    public var acceptTrusted = true
    public init() {}

    /// About 0.16 bits per pixel: 20 Mbps at 1080p60, 35 Mbps at 1440p60.
    public var bitrate: Int { Int(Double(mode.width * mode.height * mode.refreshRate) * 0.16 * quality.factor) }
}

public struct ConnectionStats: Equatable, Sendable {
    public var fps = 0.0, mbps = 0.0, latencyMs = 0.0, encodeMs = 0.0, decodeMs = 0.0, renderMs = 0.0, networkMs = 0.0, rttMs = 0.0
    public var loss = 0.0, dropped = 0, targetMbps = 0.0
}

/// The whole host. The app's window and the command-line tool both drive this one class.
@MainActor public final class HostController: ObservableObject {
    public struct Receiver: Equatable, Sendable { public var name: String; public var platform: String; public var address: String; public var link: String }

    @Published public private(set) var running = false
    @Published public private(set) var starting = false
    @Published public private(set) var receiver: Receiver?
    @Published public private(set) var stats = ConnectionStats()
    @Published public private(set) var pairingCode = Pairing.newCode()
    @Published public private(set) var problem: String?
    @Published public private(set) var trusted: [TrustedDevice] = []
    @Published public var settings: HostSettings { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }

    public let hostName = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    public let webPort: UInt16
    public var signalPort: UInt16 { webPort + 1 }
    public var displayID: CGDirectDisplayID? { display.displayID }
    public let trust: TrustStore
    public var onStats: ((ConnectionStats) -> Void)?

    private let display = VirtualDisplayManager()
    private let capture = DisplayCaptureManager()
    private let web: WebServer
    private var server: Int32 = -1
    private var sessions: [ReceiverSession] = []
    private var active: ReceiverSession?
    private var pairingSession: ReceiverSession?
    private var pipeline: VideoPipeline?
    private var bitrate = BitrateController(ceiling: 1)
    private var frameRate = FrameRateController(fps: 60)
    private var timer: Timer?
    private var work: Task<Void, Never>?
    private let save: (HostSettings) -> Void

    public init(settings: HostSettings? = nil, port: UInt16 = 47800, trustFile: URL = TrustStore.defaultFile, webRoot: URL? = nil, fixedCode: String? = nil) {
        Rtc.setUp()
        webPort = port
        trust = TrustStore(file: trustFile)
        if let settings {
            self.settings = settings
            save = { _ in }
        } else {
            self.settings = UserDefaults.standard.data(forKey: "settings").flatMap { try? JSONDecoder().decode(HostSettings.self, from: $0) } ?? HostSettings()
            save = { UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: "settings") }
        }
        web = WebServer(root: webRoot ?? Self.findWebRoot())
        trusted = trust.devices
        self.fixedCode = fixedCode
        if let fixedCode { pairingCode = fixedCode }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { Log.info("display", "Mac woke up"); self?.restartVideo() }
        }
    }
    private let fixedCode: String?

    /// Inside the app bundle, or in the source tree above a development build.
    private static func findWebRoot() -> URL {
        let bundled = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appending(path: "web")
        var folder = (Bundle.main.executableURL ?? Bundle.main.bundleURL).resolvingSymlinksInPath().deletingLastPathComponent()
        var candidates = [bundled]
        while folder.path != "/" { candidates.append(folder.appending(path: "receiver/web")); folder.deleteLastPathComponent() }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appending(path: "index.html").path) } ?? bundled
    }

    // MARK: Start and stop

    public func start() async {
        guard !running, !starting else { return }
        starting = true
        defer { starting = false }
        problem = nil
        guard DisplayCaptureManager.hasPermission else {
            DisplayCaptureManager.requestPermission()
            problem = "Screen Recording permission is needed. Turn on Mac Display in System Settings > Privacy & Security > Screen & System Audio Recording, then reopen the app."
            return
        }
        do {
            try await display.create(mode: settings.mode)
            display.onTerminated = { [weak self] in self?.displayLost() }
            capture.onStopped = { [weak self] e in DispatchQueue.main.async { MainActor.assumeIsolated { self?.captureStopped(e) } } }
            try startServers()
            running = true
        } catch {
            problem = error.localizedDescription
            Log.error("host", "start failed: \(error.localizedDescription)")
            stopServers()
            display.remove()
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        Log.info("host", "ready: http://\(Self.lanAddresses().first ?? "localhost"):\(webPort)  pairing code \(pairingCode)")
    }

    public func stop() async {
        guard running else { return }
        running = false
        timer?.invalidate()
        for s in sessions { s.end("host stopped", tell: "stopped") }
        stopServers()
        await work?.value
        await stopVideo()
        display.remove()
        Log.info("host", "stopped")
    }

    private func startServers() throws {
        Rtc.onClient = { [weak self] ws in
            let address = Rtc.string { rtcGetWebSocketRemoteAddress(ws, $0, $1) } ?? "?"
            // Accepted before the callback returns, so no message can be missed.
            let accept = { MainActor.assumeIsolated { self?.accept(ws, address) ?? { _ = rtcDeleteWebSocket(ws) }() } }
            if Thread.isMainThread { accept() } else { DispatchQueue.main.sync(execute: accept) }
        }
        var config = rtcWsServerConfiguration()
        config.port = signalPort
        config.maxMessageSize = 65536
        server = rtcCreateWebSocketServer(&config) { _, ws, _ in Rtc.onClient?(ws) }
        guard server >= 0 else { throw DisplayError("Port \(signalPort) is already in use. Is another copy of the host running?") }
        web.onFailure = { [weak self] message in DispatchQueue.main.async { MainActor.assumeIsolated { self?.problem = message } } }
        try web.start(port: webPort, name: hostName, txt: txt)
    }

    private func stopServers() {
        web.stop()
        if server >= 0 { let s = server; server = -1; DispatchQueue.global().async { rtcDeleteWebSocketServer(s) } }
    }

    private var txt: [String: String] {
        ["v": "1", "id": trust.hostID, "sig": "\(signalPort)", "w": "\(settings.mode.width)", "h": "\(settings.mode.height)", "fps": "\(settings.mode.refreshRate)"]
    }

    // MARK: Video

    private func startVideo() async {
        guard running, let session = active, let peer = session.peer else { return }
        await stopVideo()
        do {
            if display.displayID == nil { try await display.create(mode: settings.mode) }
            guard running, active === session else { return }
            bitrate = BitrateController(ceiling: settings.bitrate)
            frameRate = FrameRateController(fps: settings.mode.refreshRate)
            let p = try VideoPipeline(mode: settings.mode, bitrate: settings.bitrate, profile: session.profile, peer: peer)
            pipeline = p
            capture.onFrame = { [weak p] in p?.push($0) }
            peer.send(control: ["t": "config", "width": settings.mode.width, "height": settings.mode.height, "fps": settings.mode.refreshRate])
            try await capture.start(displayID: display.displayID!, mode: settings.mode)
            problem = nil
        } catch {
            Log.error("capture", "video failed, retrying: \(error.localizedDescription)")
            problem = error.localizedDescription
            await stopVideo()
            try? await Task.sleep(for: .seconds(1))
            if running, active === session { Task { self.restartVideo() } }
        }
    }

    private func stopVideo() async {
        capture.onFrame = nil
        await capture.stop()
        pipeline?.stop()
        pipeline = nil
    }

    /// Video changes run one after another, never interleaved.
    private func enqueue(_ body: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task { await previous?.value; await body() }
    }

    private func restartVideo() { if active != nil { enqueue { await self.startVideo() } } }

    private func captureStopped(_ error: Error) {
        if (error as? SCStreamError)?.code == .userStopped {
            problem = "Screen capture was stopped from the menu bar."
            Task { await stop() }
            return
        }
        Task { try? await Task.sleep(for: .milliseconds(500)); restartVideo() }
    }

    private func displayLost() {
        enqueue {
            guard self.running else { return }
            do { try await self.display.create(mode: self.settings.mode) } catch { self.problem = error.localizedDescription }
            await self.startVideo()
        }
    }

    private func settingsChanged(from old: HostSettings) {
        save(settings)
        guard running, settings.mode != old.mode || settings.quality != old.quality else { return }
        web.advertise(name: hostName, txt: txt)
        enqueue {
            do { try await self.display.change(mode: self.settings.mode) } catch { self.problem = error.localizedDescription }
            await self.startVideo()
        }
    }

    // MARK: Receivers

    private func accept(_ ws: Int32, _ address: String) {
        guard running || starting, sessions.filter({ !$0.authenticated }).count < 8 else {
            DispatchQueue.global().async { rtcDeleteWebSocket(ws) }
            return
        }
        sessions.append(ReceiverSession(socket: ws, address: Self.plainAddress(address), delegate: self))
    }

    public func disconnectReceiver() { active?.end("disconnected by the Mac", tell: "disconnected") }

    public func forget(_ device: TrustedDevice) {
        trust.forget(device.id)
        trusted = trust.devices
        for s in sessions where s.id == device.id { s.end("device forgotten", tell: "not-trusted") }
    }

    private func tick() {
        for s in sessions where s.isStale { s.end("timed out") }
        guard let pipeline, active != nil else { return }
        if pipeline.isStalled {
            Log.error("encoder", "the encoder stopped responding; starting a new one")
            return restartVideo()
        }
        let p = pipeline.takeStats()
        stats.mbps = p.mbps
        stats.encodeMs = p.encodeMs
        stats.dropped = p.dropped
        stats.targetMbps = Double(bitrate.current) / 1e6
        onStats?(stats)
        active?.peer?.send(control: ["t": "stats", "mbps": p.mbps, "encode": p.encodeMs, "send": p.sendMs, "captureFps": p.captureFPS, "dropped": p.dropped])
        Log.debug("stats", String(format: "capture %.0f fps, wait %.1f, encode %.1f, send %.1f ms, %.1f/%.1f Mbps, dropped %d | receiver %.0f fps, net %.1f, decode %.1f, render %.1f, latency %.1f ms, loss %.2f%%",
            p.captureFPS, p.waitMs, p.encodeMs, p.sendMs, p.mbps, stats.targetMbps, p.dropped, stats.fps, stats.networkMs, stats.decodeMs, stats.renderMs, stats.latencyMs, stats.loss * 100))
    }

    // MARK: Addresses

    /// IPv4 addresses a receiver can use, wired first. Includes 169.254.x.x for a direct cable.
    public static func lanAddresses() -> [String] {
        interfaces().filter { $0.ip.contains(".") && $0.name.hasPrefix("en") || $0.name.hasPrefix("bridge") && $0.ip.contains(".") }
            .sorted { (linkName($0.name) == "Wi-Fi" ? 1 : 0, $0.name) < (linkName($1.name) == "Wi-Fi" ? 1 : 0, $1.name) }.map(\.ip)
    }

    private static func interfaces() -> [(name: String, ip: String)] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { p in
            guard let a = p?.pointee, let sa = a.ifa_addr, [AF_INET, AF_INET6].contains(Int32(sa.pointee.sa_family)) else { return nil }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return (String(cString: a.ifa_name), String(String(cString: host).split(separator: "%")[0]))
        }
    }

    private static func linkName(_ interface: String) -> String {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        guard let i = all.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == interface }) else {
            return interface.hasPrefix("lo") ? "This Mac" : interface.hasPrefix("utun") ? "VPN" : interface
        }
        return SCNetworkInterfaceGetInterfaceType(i) == kSCNetworkInterfaceTypeIEEE80211 ? "Wi-Fi" : "Ethernet"
    }

    /// "[::ffff:192.168.1.4]:51234" -> "192.168.1.4"
    private static func plainAddress(_ s: String) -> String {
        var host = s[..<(s.lastIndex(of: ":") ?? s.endIndex)]
        host = host.drop { $0 == "[" }
        if host.last == "]" { host = host.dropLast() }
        return host.hasPrefix("::ffff:") ? String(host.dropFirst(7)) : String(host)
    }
}

extension HostController: ReceiverSession.Delegate {
    var mode: DisplayMode { settings.mode }
    var acceptsTrusted: Bool { settings.acceptTrusted }

    /// One pairing attempt at a time, and every attempt uses up the code.
    func beginPairing(_ s: ReceiverSession) -> Int? {
        guard pairingSession == nil else { return nil }
        pairingSession = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak s] in
            if let s, self?.pairingSession === s { s.end("pairing timed out", tell: "timeout") }
        }
        return Int(pairingCode)
    }

    func endPairing(_ s: ReceiverSession, success: Bool) {
        if !success { Log.error("pairing", "failed attempt from \(s.name) at \(s.address)") }
        pairingSession = nil
        if fixedCode == nil { pairingCode = Pairing.newCode() }
    }

    func sessionReady(_ s: ReceiverSession) {
        guard active !== s else { return }
        if let old = active { old.end("replaced by \(s.name)", tell: "replaced") }
        active = s
        trusted = trust.devices
        let local = s.peer?.localAddress.map(Self.plainAddress) ?? ""
        let link = Self.interfaces().first { $0.ip == local }.map { Self.linkName($0.name) } ?? "LAN"
        receiver = Receiver(name: s.name, platform: s.platform, address: s.address, link: link)
        Log.info("connection", "streaming to \(s.name) at \(s.address) over \(link)")
        restartVideo()
    }

    func session(_ s: ReceiverSession, stats m: [String: Any]) {
        guard s === active else { return }
        func n(_ k: String) -> Double { let v = (m[k] as? NSNumber)?.doubleValue ?? 0; return v.isFinite ? v : 0 }
        stats.fps = n("fps"); stats.latencyMs = n("latency"); stats.decodeMs = n("decode"); stats.renderMs = n("render")
        stats.networkMs = n("network"); stats.rttMs = n("rtt"); stats.loss = min(1, max(0, n("loss")))
        if let bps = bitrate.update(loss: stats.loss, delay: n("queue"), now: ProcessInfo.processInfo.systemUptime) {
            Log.info("encoder", String(format: "bitrate %.1f Mbps (loss %.1f%%, queue %.0f ms)", Double(bps) / 1e6, stats.loss * 100, n("queue")))
            pipeline?.setBitrate(bps)
        }
        if let d = frameRate.update(backlog: n("backlog"), decode: stats.decodeMs) {
            Log.info("encoder", String(format: "receiver backlog %.0f ms, decode %.0f ms: sending %d fps", n("backlog"), stats.decodeMs, settings.mode.refreshRate / d))
            pipeline?.setFrameDivisor(d)
        }
    }

    func sessionEnded(_ s: ReceiverSession) {
        sessions.removeAll { $0 === s }
        guard active === s else { return }
        active = nil
        receiver = nil
        stats = ConnectionStats()
        enqueue { if self.active == nil { await self.stopVideo() } }
    }
}
