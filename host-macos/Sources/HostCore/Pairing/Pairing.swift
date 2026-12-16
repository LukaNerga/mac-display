import CryptoKit
import Foundation

/// Pairing and authentication math. The protocol is described in docs/security.md;
/// the JavaScript and C++ receivers implement the same functions.
public enum Pairing {
    public static let rounds = 20  // A 6-digit code fits in 20 bits.

    public static func randomHex(_ bytes: Int) -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    public static func newCode() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }

    static func isHex(_ s: String, bytes: Int) -> Bool {
        s.utf8.count == bytes * 2 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The DTLS certificate fingerprint. Refuses descriptions that contain several different ones.
    public static func fingerprint(sdp: String) -> String? {
        let found = Set(sdp.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("a=fingerprint:") }.map { $0.lowercased() })
        guard found.count == 1, let line = found.first, line.hasPrefix("a=fingerprint:sha-256 ") else { return nil }
        let hex = line.dropFirst("a=fingerprint:sha-256 ".count).filter { $0 != ":" && $0 != " " }
        return isHex(String(hex), bytes: 32) ? String(hex) : nil
    }

    /// Everything both sides must agree on. A man in the middle has a different certificate,
    /// so the transcripts differ and no proof or commitment matches.
    public static func transcript(hostID: String, receiverID: String, hostFingerprint: String, receiverFingerprint: String,
                                  hostNonce: String, receiverNonce: String) -> String {
        let text = ["macdisplay/1", hostID, receiverID, hostFingerprint, receiverFingerprint, hostNonce, receiverNonce].joined(separator: "\n")
        return hex(SHA256.hash(data: Data(text.utf8)))
    }

    /// Commitment to one bit of the code, hidden by a random nonce until it is revealed.
    public static func commitment(nonce: String, transcript: String, role: String, round: Int, code: Int) -> String {
        hmac(key: nonce, "\(transcript)|\(role)|\(round)|\((code >> round) & 1)")
    }

    public static func proof(token: String, transcript: String, role: String) -> String {
        hmac(key: token, "\(transcript)|\(role)|proof")
    }

    /// Keys are the ASCII bytes of their hex form, which keeps the three implementations trivial.
    static func hmac(key: String, _ message: String) -> String {
        hex(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(key.utf8))))
    }

    static func equal(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        return x.count == y.count && zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

public struct TrustedDevice: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var platform: String
    public var token: String
    public var paired: Date
}

/// Paired receivers and this host's identity, readable only by the current user.
@MainActor public final class TrustStore {
    private struct Contents: Codable { var hostID: String; var devices: [TrustedDevice] }
    private var contents: Contents
    private let file: URL

    public nonisolated static var defaultFile: URL {
        URL.applicationSupportDirectory.appending(path: "MacDisplayHost/trusted-devices.json")
    }

    public init(file: URL = TrustStore.defaultFile) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Contents.self, from: data) {
            contents = saved
        } else {
            contents = Contents(hostID: Pairing.randomHex(16), devices: [])
            save()
        }
    }

    public var hostID: String { contents.hostID }
    public var devices: [TrustedDevice] { contents.devices }
    public func device(_ id: String) -> TrustedDevice? { contents.devices.first { $0.id == id } }
    public func trust(_ d: TrustedDevice) { contents.devices.removeAll { $0.id == d.id }; contents.devices.append(d); save() }
    public func forget(_ id: String) { contents.devices.removeAll { $0.id == id }; save() }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(contents).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { Log.error("pairing", "could not save trusted devices: \(error.localizedDescription)") }
    }
}
