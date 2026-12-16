import HostCore
import ServiceManagement
import SwiftUI

@main struct MacDisplayHostApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Mac Display", id: "main") {
            HostView(host: delegate.host).frame(width: 420)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.top)
        // Opening the app always shows its window, even if it was closed last time.
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        MenuBarExtra {
            MenuContent(host: delegate.host)
        } label: {
            MenuIcon(host: delegate.host)
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let host = HostController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        if host.settings.autoStart { Task { await host.start() } }
    }

    /// Closing the window keeps the display alive; the menu bar item remains.
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard host.running else { return .terminateNow }
        Task {
            await host.stop()
            try? await Task.sleep(for: .milliseconds(300))  // let the goodbye reach the receiver
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private struct MenuIcon: View {
    @ObservedObject var host: HostController
    var body: some View { Image(systemName: host.receiver != nil ? "display.2" : host.running ? "display" : "display.trianglebadge.exclamationmark") }
}

private struct MenuContent: View {
    @ObservedObject var host: HostController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let r = host.receiver {
            Text("Connected to \(r.name)")
            Button("Disconnect Receiver") { host.disconnectReceiver() }
        } else if host.running {
            Text("Waiting for a receiver")
            Text("Pairing code \(host.pairingCode)")
        }
        Button(host.running ? "Stop Display" : "Start Display") { Task { if host.running { await host.stop() } else { await host.start() } } }
            .disabled(host.starting)
        Divider()
        Button("Open Window") { openWindow(id: "main"); NSApp.activate() }
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct HostView: View {
    @ObservedObject var host: HostController
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?
    @State private var showSettings = false

    private struct Preset: Identifiable { let id: String; let mode: DisplayMode }
    private static let presets = [
        Preset(id: "Performance", mode: DisplayMode(1280, 720, 30)), Preset(id: "Balanced", mode: DisplayMode(1920, 1080, 30)),
        Preset(id: "Smooth", mode: DisplayMode(1920, 1080, 60)), Preset(id: "LAN Ultra", mode: DisplayMode(2560, 1440, 60)),
    ]

    var body: some View {
        Form {
            Section { header }
            problemSection
            if host.running { receiverSection }
            Section("Virtual Display") {
                Picker("Preset", selection: preset) {
                    ForEach(Self.presets) { Text($0.id).tag($0.id) }
                    if preset.wrappedValue == "Custom" { Text("Custom").tag("Custom") }
                }
                Picker("Resolution", selection: $host.settings.mode.resolutionKey) {
                    ForEach(DisplayMode.resolutions, id: \.0) { Text(verbatim: "\($0.0) × \($0.1)").tag("\($0.0)x\($0.1)") }
                }
                Picker("Refresh rate", selection: $host.settings.mode.refreshRate) {
                    ForEach(DisplayMode.refreshRates, id: \.self) { Text("\($0) Hz").tag($0) }
                }
                Picker("Picture quality", selection: $host.settings.quality) {
                    ForEach(Quality.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
            }
            Section {
                DisclosureGroup("Settings", isExpanded: $showSettings) {
                    Toggle("Automatically create virtual display", isOn: $host.settings.autoStart)
                    Toggle("Auto-connect trusted receivers", isOn: $host.settings.acceptTrusted)
                    Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                    if let loginProblem { Text(loginProblem).font(.caption).foregroundStyle(.orange) }
                    ForEach(host.trusted) { d in
                        LabeledContent { Button("Forget", role: .destructive) { host.forget(d) } } label: {
                            Text(d.name)
                            Text("Trusted receiver, \(d.platform)")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Mac Display").font(.title2.bold())
                Label(statusText, systemImage: "circle.fill")
                    .labelStyle(StatusLabel(color: host.receiver != nil ? .green : host.running ? .orange : .secondary))
            }
            Spacer()
            Button(host.running ? "Stop" : "Start") { Task { if host.running { await host.stop() } else { await host.start() } } }
                .controlSize(.large)
                .disabled(host.starting)
        }
    }

    private var statusText: String {
        if let r = host.receiver { return "Connected to \(r.name)" }
        return host.running ? "Ready, waiting for a computer" : host.starting ? "Starting" : "Off"
    }

    @ViewBuilder private var problemSection: some View {
        if let problem = host.problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                if problem.contains("Screen Recording") {
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                }
            }
        }
    }

    @ViewBuilder private var receiverSection: some View {
        if let r = host.receiver {
            Section("Receiver") {
                LabeledContent(r.name, value: "\(r.address)  \(r.link)")
                LabeledContent("Resolution", value: "\(host.settings.mode.width) × \(host.settings.mode.height)")
                LabeledContent("FPS", value: String(format: "%.0f", host.stats.fps))
                LabeledContent("Bitrate", value: String(format: "%.1f Mbps", host.stats.mbps))
                LabeledContent("Latency", value: host.stats.latencyMs > 0 ? String(format: "%.0f ms", host.stats.latencyMs) : "Measuring")
                Button("Disconnect") { host.disconnectReceiver() }
            }
        } else {
            Section("Connect a Receiver") {
                LabeledContent("Pairing code") {
                    Text(host.pairingCode).font(.system(.title, design: .monospaced)).textSelection(.enabled)
                }
                ForEach(HostController.lanAddresses(), id: \.self) { ip in
                    LabeledContent("Address", value: "http://\(ip):\(String(host.webPort))").textSelection(.enabled)
                }
                Text("Open the address in a browser on the other computer, or use the receiver app there.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var preset: Binding<String> {
        Binding(get: { Self.presets.first { $0.mode == host.settings.mode }?.id ?? "Custom" },
                set: { name in if let p = Self.presets.first(where: { $0.id == name }) { host.settings.mode = p.mode } })
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
        } catch { loginProblem = "Could not change this: \(error.localizedDescription)" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

private struct StatusLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 9)).foregroundStyle(color)
            configuration.title.foregroundStyle(.secondary)
        }
    }
}

private extension DisplayMode {
    var resolutionKey: String {
        get { "\(width)x\(height)" }
        set { if let r = Self.resolutions.first(where: { "\($0.0)x\($0.1)" == newValue }) { (width, height) = r } }
    }
}
