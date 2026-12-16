import AppKit
import HostCore

// Developer tool: exercises each host component on its own.
func describeDisplays() {
    for d in VirtualDisplayManager.onlineDisplays() {
        let b = CGDisplayBounds(d)
        let name = NSScreen.screens.first { ($0.deviceDescription[.init("NSScreenNumber")] as? UInt32) == d }?.localizedName ?? "?"
        let hz = CGDisplayCopyDisplayMode(d)?.refreshRate ?? 0
        print("  #\(d) \(name) main=\(CGDisplayIsMain(d)) mirrored=\(CGDisplayIsInMirrorSet(d)) origin=(\(Int(b.minX)),\(Int(b.minY))) size=\(Int(b.width))x\(Int(b.height)) @\(hz)Hz")
    }
}

@MainActor func vdisplayTest(hold: Double) async throws {
    let manager = VirtualDisplayManager()
    print("before:"); describeDisplays()
    let main = CGMainDisplayID()
    for mode in [DisplayMode(1920, 1080, 60), DisplayMode(1280, 720, 30), DisplayMode(2560, 1440, 60), DisplayMode(1920, 1080, 30), DisplayMode(1920, 1080, 60)] {
        try await manager.create(mode: mode)
        let id = manager.displayID!
        precondition(CGMainDisplayID() == main, "main display changed")
        precondition(CGDisplayIsInMirrorSet(id) == 0, "mirrored")
        precondition(CGDisplayCopyDisplayMode(id)?.refreshRate == Double(mode.refreshRate), "refresh rate")
        print("mode \(mode):"); describeDisplays()
    }
    try await Task.sleep(for: .seconds(hold))
    manager.remove()
    try await Task.sleep(for: .seconds(1))
    print("after removal:"); describeDisplays()
    try await manager.create(mode: DisplayMode(1920, 1080, 60))
    print("recreated:"); describeDisplays()
    manager.remove()
    try await Task.sleep(for: .seconds(1))
}

/// Virtual display -> capture -> encoder, with measurements. Writes the capture as PNG and the video as .h264.
@MainActor func pipelineTest(mode: DisplayMode, bitrate: Int, lowLatency: Bool, out: URL) async throws {
    let manager = VirtualDisplayManager()
    try await manager.create(mode: mode)
    defer { manager.remove() }
    let pattern = try await TestPattern(displayID: manager.displayID!)
    let encoder = try H264Encoder(mode: mode, bitrate: bitrate, profile: .high, lowLatencyRateControl: lowLatency)
    let capture = DisplayCaptureManager()
    let lock = NSLock()
    var captureDelay = Meter(), encodeTime = Meter(), glass = Meter(), bytes = 0, keys = 0
    var video = Data(), last: CapturedFrame?, unreadable = 0
    encoder.onFrame = { f in lock.withLock {
        encodeTime.add(Double(f.encodeEnd - f.encodeStart) / 1000); bytes += f.data.count; video.append(f.data); keys += f.isKeyframe ? 1 : 0 } }
    capture.onFrame = { f in
        let drawn = TestPattern.read(f.pixelBuffer)
        lock.withLock {
            last = f
            captureDelay.add(Double(f.receivedTime - f.displayTime) / 1000)
            if let drawn { glass.add(Double(f.receivedTime - drawn) / 1000) } else { unreadable += 1 }
        }
        encoder.encode(f)
    }
    try await capture.start(displayID: manager.displayID!, mode: mode)
    try await Task.sleep(for: .seconds(1))
    lock.withLock { captureDelay = Meter(); encodeTime = Meter(); glass = Meter(); bytes = 0; unreadable = 0 }
    _ = encoder.takeDropped()
    let seconds = 5.0
    try await Task.sleep(for: .seconds(seconds))
    lock.withLock {
        let c = captureDelay.take(), e = encodeTime.take(), g = glass.take()
        print(String(format: "%dx%d@%d lowLatencyRC=%@: capture %.1f fps, display->capture %.1f ms (max %.1f), draw->capture %.1f ms, encode %.1f ms (max %.1f), encoded %.1f fps, dropped %d, %.1f Mbps, keyframes %d, unreadable %d",
            mode.width, mode.height, mode.refreshRate, "\(lowLatency)", Double(c.count) / seconds, c.avg, c.max, g.avg, e.avg, e.max,
            Double(e.count) / seconds, encoder.takeDropped(), Double(bytes) * 8 / seconds / 1e6, keys, unreadable))
    }
    await capture.stop()
    encoder.stop()
    pattern.close()
    try lock.withLock {
        try video.write(to: out.appendingPathExtension("h264"))
        if let last {
            let image = CIImage(cvPixelBuffer: last.pixelBuffer)
            try CIContext().writePNGRepresentation(of: image, to: out.appendingPathExtension("png"), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
    }
}

let args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? { args.firstIndex(of: "--" + name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
func modeOption() -> DisplayMode {
    let p = (option("mode") ?? "1920x1080@60").split(whereSeparator: { "x@".contains($0) }).compactMap { Int($0) }
    return p.count == 3 ? DisplayMode(p[0], p[1], p[2]) : DisplayMode(1920, 1080, 60)
}
var keepAlive: Any?
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do {
        switch args.first {
        case "displays": describeDisplays()
        case "vdisplay": try await vdisplayTest(hold: option("hold").flatMap(Double.init) ?? 1)
        case "pipeline":
            try await pipelineTest(mode: modeOption(), bitrate: (option("mbps").flatMap(Int.init) ?? 20) * 1_000_000,
                                   lowLatency: option("rc") != "normal", out: URL(filePath: option("out") ?? "/tmp/macdisplay-pipeline"))
        case "serve":  // The complete host without a window.
            var settings = HostSettings()
            settings.mode = modeOption()
            let trust = option("trust").map { URL(filePath: $0) } ?? TrustStore.defaultFile
            let host = HostController(settings: settings, port: option("port").flatMap(UInt16.init) ?? 47800, trustFile: trust, fixedCode: option("code"))
            keepAlive = host
            await host.start()
            guard host.running else { throw DisplayError(host.problem ?? "not started") }
            let pattern = args.contains("--pattern") ? try await TestPattern(displayID: host.displayID!) : nil
            // Lines on stdin change settings live, e.g. "mode 1280x720@30", for tests.
            DispatchQueue.global().async {
                while let line = readLine() {
                    DispatchQueue.main.async {
                        let w = line.split(separator: " ")
                        if w.first == "mode", w.count == 2 {
                            let p = w[1].split(whereSeparator: { "x@".contains($0) }).compactMap { Int($0) }
                            if p.count == 3 { host.settings.mode = DisplayMode(p[0], p[1], p[2]) }
                        } else if w.first == "quit" { Task { await host.stop(); exit(0) } }
                    }
                }
            }
            signal(SIGTERM, SIG_IGN)
            let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
            term.setEventHandler { Task { await host.stop(); try? await Task.sleep(for: .milliseconds(400)); exit(0) } }
            term.resume()
            try await Task.sleep(for: .seconds(option("seconds").flatMap(Double.init) ?? 1e6))
            pattern?.close()
            await host.stop()
            try await Task.sleep(for: .milliseconds(400))
        case "pattern":  // Draw the latency test pattern on an existing display.
            guard let id = option("display").flatMap(UInt32.init) else { throw DisplayError("--display ID required") }
            keepAlive = try await TestPattern(displayID: id)
            try await Task.sleep(for: .seconds(option("seconds").flatMap(Double.init) ?? 30))
        default:
            print("""
            usage: mdtool displays
                   mdtool vdisplay [--hold seconds]
                   mdtool pipeline [--mode 1920x1080@60] [--mbps 20] [--rc normal] [--out path]
                   mdtool serve [--mode 1920x1080@60] [--port 47800] [--code 123456] [--pattern] [--seconds N] [--trust file]
                   mdtool pattern --display ID [--seconds 30]
            """)
        }
        exit(0)
    } catch {
        print("FAILED: \(error.localizedDescription)")
        exit(1)
    }
}
app.run()
