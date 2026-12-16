import Foundation
import os

/// Development log: unified logging plus stderr. Debug lines need MACDISPLAY_DEBUG=1.
public enum Log {
    public static let verbose = ProcessInfo.processInfo.environment["MACDISPLAY_DEBUG"] == "1"
    private static let start = Date()

    public static func info(_ area: String, _ message: String) { write("INFO ", area, message) }
    public static func error(_ area: String, _ message: String) { write("ERROR", area, message) }
    public static func debug(_ area: String, _ message: @autoclosure () -> String) {
        if verbose { write("DEBUG", area, message()) }
    }

    private static func write(_ level: String, _ area: String, _ message: String) {
        Logger(subsystem: "local.macdisplay.host", category: area).log("\(message, privacy: .public)")
        let line = String(format: "%8.3f %@ [%@] %@\n", Date().timeIntervalSince(start), level, area, message)
        FileHandle.standardError.write(Data(line.utf8))
    }
}
