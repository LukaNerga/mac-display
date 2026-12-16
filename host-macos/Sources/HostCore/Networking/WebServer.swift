import Foundation
import Network

/// Serves the browser receiver's static files and advertises the host over Bonjour.
/// Read-only, GET-only, no directory access outside the fixed file list.
final class WebServer: @unchecked Sendable {
    private static let files = ["/": ("index.html", "text/html; charset=utf-8"),
                                "/app.js": ("app.js", "text/javascript; charset=utf-8"),
                                "/pairing.js": ("pairing.js", "text/javascript; charset=utf-8"),
                                "/style.css": ("style.css", "text/css; charset=utf-8")]
    private let queue = DispatchQueue(label: "web")
    private let root: URL
    private var listener: NWListener?
    var onFailure: ((String) -> Void)?

    init(root: URL) { self.root = root }

    func start(port: UInt16, name: String, txt: [String: String]) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        l.service = Self.service(name, txt)
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: Log.info("discovery", "web receiver on port \(port), advertising '\(name)' as _macdisplay._tcp")
            case .failed(let e), .waiting(let e):
                Log.error("network", "listener: \(e.localizedDescription)")
                self?.onFailure?("Port \(port) is not available: \(e.localizedDescription)")
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.start(queue: queue)
        listener = l
    }

    func advertise(name: String, txt: [String: String]) { listener?.service = Self.service(name, txt) }
    func stop() { listener?.cancel(); listener = nil }

    private static func service(_ name: String, _ txt: [String: String]) -> NWListener.Service {
        NWListener.Service(name: name, type: "_macdisplay._tcp", txtRecord: NWTXTRecord(txt))
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { c.cancel() }
        receive(c, Data())
    }

    private func receive(_ c: NWConnection, _ soFar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self, let data, error == nil else { c.cancel(); return }
            let request = soFar + data
            if request.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.respond(c, request)
            } else if done || request.count > 16384 {
                c.cancel()
            } else {
                self.receive(c, request)
            }
        }
    }

    private func respond(_ c: NWConnection, _ request: Data) {
        let first = String(decoding: request.prefix(while: { $0 != 13 }), as: UTF8.self).split(separator: " ")
        var status = "404 Not Found", type = "text/plain", body = Data("Not found".utf8)
        if first.count == 3, first[0] == "GET" {
            let path = String(first[1].split(separator: "?", omittingEmptySubsequences: false)[0])
            if let (file, mime) = Self.files[path], let data = try? Data(contentsOf: root.appending(path: file)) {
                (status, type, body) = ("200 OK", mime, data)
            }
        } else {
            (status, body) = ("400 Bad Request", Data("Bad request".utf8))
        }
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
            + "Content-Security-Policy: default-src 'self'; img-src 'self' data:; connect-src ws:; media-src blob: mediastream:; frame-ancestors 'none'\r\n"
            + "X-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
    }
}
