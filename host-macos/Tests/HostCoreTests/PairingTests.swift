import XCTest
@testable import HostCore

final class PairingTests: XCTestCase {
    // The same vectors are checked by receiver/web/test.mjs and receiver/core/tests.cpp.
    static let transcript = Pairing.transcript(hostID: "h", receiverID: "r", hostFingerprint: "f1", receiverFingerprint: "f2", hostNonce: "n1", receiverNonce: "n2")

    func testSharedVectors() {
        print("VECTORS", Self.transcript, Pairing.commitment(nonce: "00ff", transcript: Self.transcript, role: "host", round: 3, code: 482731),
              Pairing.proof(token: "abcd", transcript: Self.transcript, role: "receiver"))
    }

    func testFingerprintRejectsAmbiguousDescriptions() {
        let a = "a=fingerprint:sha-256 " + Array(repeating: "AB", count: 32).joined(separator: ":")
        let b = "a=fingerprint:sha-256 " + Array(repeating: "CD", count: 32).joined(separator: ":")
        XCTAssertEqual(Pairing.fingerprint(sdp: "v=0\r\n\(a)\r\nm=video\r\n\(a)\r\n"), String(repeating: "ab", count: 32))
        XCTAssertNil(Pairing.fingerprint(sdp: "\(a)\r\n\(b)\r\n"))
        XCTAssertNil(Pairing.fingerprint(sdp: "v=0\r\n"))
        XCTAssertNil(Pairing.fingerprint(sdp: "a=fingerprint:sha-1 AB:CD\r\n"))
    }

    func testCodesFitInTheRounds() {
        XCTAssertLessThan(999_999, 1 << Pairing.rounds)
        for _ in 0..<100 { XCTAssertEqual(Pairing.newCode().count, 6) }
    }

    @MainActor func testTrustStoreKeepsDevicesPrivately() throws {
        let file = URL.temporaryDirectory.appending(path: "md-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = TrustStore(file: file)
        store.trust(TrustedDevice(id: "a", name: "pc", platform: "linux", token: "t", paired: Date()))
        let again = TrustStore(file: file)
        XCTAssertEqual(again.hostID, store.hostID)
        XCTAssertEqual(again.device("a")?.token, "t")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        again.forget("a")
        XCTAssertTrue(TrustStore(file: file).devices.isEmpty)
    }
}

final class BitrateTests: XCTestCase {
    func testBacksOffAndRecovers() {
        var c = BitrateController(ceiling: 20_000_000)
        XCTAssertNil(c.update(loss: 0, delay: 0, now: 0))
        XCTAssertNil(c.update(loss: 0.08, delay: 0, now: 1), "ordinary Wi-Fi loss is repaired, not punished")
        XCTAssertEqual(c.update(loss: 0.2, delay: 0, now: 2), 18_000_000)
        XCTAssertNil(c.update(loss: 0.2, delay: 0, now: 2.5), "at most one cut per second")
        XCTAssertEqual(c.update(loss: 0, delay: 60, now: 3.5), 13_500_000, "a filling queue means the link is full")
        for t in 0..<50 { _ = c.update(loss: 0, delay: 0, now: 7 + Double(t)) }
        XCTAssertEqual(c.current, 14_400_000, "stays under 80% of the rate that failed")
        for t in 0..<60 { _ = c.update(loss: 0, delay: 0, now: 60 + Double(t)) }
        XCTAssertEqual(c.current, 20_000_000, "tries the full rate again after a minute")
        for t in 0..<60 { _ = c.update(loss: 0.5, delay: 0, now: 200 + Double(t) * 2) }
        XCTAssertEqual(c.current, 2_500_000)
    }
}

final class FrameRateTests: XCTestCase {
    func testSlowReceiverGetsFewerFramesAndRecovers() {
        var c = FrameRateController(fps: 60)
        XCTAssertNil(c.update(backlog: 100, decode: 25), "one bad second is not enough")
        XCTAssertEqual(c.update(backlog: 100, decode: 25), 2)
        for _ in 0..<30 { XCTAssertNil(c.update(backlog: 1, decode: 25), "still too slow for 60 fps") }
        var result: Int?
        for _ in 0..<8 { result = c.update(backlog: 1, decode: 5) }
        XCTAssertEqual(result, 1)
    }
}
