import Foundation
import Network

/// One HTTP request as a loopback server read it: whole, body included (PAPER-REDIRECTS r5, 2.2).
struct RecordedRequest: Sendable, CustomStringConvertible {
    let method: String
    /// The request target as sent: the path and, if any, its query.
    let target: String
    let path: String
    let query: [String: String]
    /// Names lowercased.
    let headers: [String: String]
    let body: Data

    var line: String { "\(method) \(target)" }
    var bodyText: String { String(decoding: body, as: UTF8.self) }
    var description: String {
        let h = headers.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ";")
        return "\(line) headers=\(h) body=\(bodyText)"
    }
}

enum LoopbackError: Error { case noListener(String) }

/// A plain HTTP server on the loopback only, for the redirect tests. It reads each request whole (the head, then exactly
/// Content-Length bytes of body) before it answers, so a POST can't be reset into a false nothing. It records the
/// request, answers once, and closes the connection. Bytes that never made a whole request are still recorded, as
/// PARTIAL: anything that reached it counts.
final class LoopbackHTTP: @unchecked Sendable {
    typealias Answer = @Sendable (RecordedRequest, Int) -> String

    private(set) var port: UInt16 = 0
    private var listeners: [NWListener] = []
    private let queue = DispatchQueue(label: "dev.vory.tests.loopback-http")
    private let answer: Answer
    private let lock = NSLock()
    private var recorded: [RecordedRequest] = []

    var requests: [RecordedRequest] { lock.withLock { recorded } }
    var count: Int { requests.count }

    private init(answer: @escaping Answer) { self.answer = answer }

    /// R: 127.0.0.1 only, on a free port. `answer` gets each request and how many came before it.
    static func redirector(_ answer: @escaping Answer) throws -> LoopbackHTTP {
        let server = LoopbackHTTP(answer: answer)
        guard let l = server.listen(host: "127.0.0.1", port: .any), let p = l.port else { throw LoopbackError.noListener("127.0.0.1") }
        server.listeners = [l]
        server.port = p.rawValue
        return server
    }

    /// S (and ReconnectProblemTests' landing): 127.0.0.1 and ::1 at one port, so `localhost` reaches it whichever address
    /// it tries. It answers 200 {} to a request and 403 to a WebSocket upgrade; it never completes an upgrade.
    static func recorder() throws -> LoopbackHTTP {
        for _ in 0..<5 {
            let server = LoopbackHTTP(answer: { q, _ in
                q.headers["upgrade"] != nil ? LoopbackHTTP.redirect(403, to: nil) : LoopbackHTTP.json(200, "{}")
            })
            guard let v4 = server.listen(host: "127.0.0.1", port: .any) else { continue }
            guard let p = v4.port else { v4.cancel(); continue }
            guard let v6 = server.listen(host: "::1", port: p) else { v4.cancel(); continue }
            server.listeners = [v4, v6]
            server.port = p.rawValue
            return server
        }
        throw LoopbackError.noListener("127.0.0.1 and ::1 at one port, 5 tries")
    }

    func stop() { queue.sync { for l in listeners { l.cancel() } } }

    // MARK: Answers

    static func redirect(_ code: Int, to location: String?, extra: [String: String] = [:]) -> String {
        var head = "HTTP/1.1 \(code) X\r\n"
        if let location { head += "Location: \(location)\r\n" }
        for (k, v) in extra.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        return head + "Content-Length: 0\r\nConnection: close\r\n\r\n"
    }
    static func json(_ code: Int, _ body: String) -> String {
        "HTTP/1.1 \(code) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    }
    static func html(_ code: Int, _ body: String) -> String {
        "HTTP/1.1 \(code) X\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    }

    // MARK: Listening, loopback only

    private final class Ready: @unchecked Sendable {
        private let lock = NSLock()
        private var ok = false
        func set() { lock.withLock { ok = true } }
        var value: Bool { lock.withLock { ok } }
    }

    private func listen(host: NWEndpoint.Host, port: NWEndpoint.Port) -> NWListener? {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: host, port: port)
        guard let l = try? NWListener(using: params) else { return nil }
        let signal = DispatchSemaphore(value: 0)
        let ready = Ready()
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.set(); signal.signal()
            case .failed, .cancelled: signal.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.start(queue: queue)
        _ = signal.wait(timeout: .now() + 5)
        guard ready.value else { l.cancel(); return nil }
        return l
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, buffer: Data())
    }

    private func read(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            var buf = buffer
            if let data { buf.append(data) }
            let ended = isComplete || error != nil
            if let request = Self.parse(buf, ended: ended) {
                let index: Int = lock.withLock { recorded.append(request); return recorded.count - 1 }
                let reply = answer(request, index)
                c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
            } else if ended {
                c.cancel()
            } else {
                read(c, buffer: buf)
            }
        }
    }

    /// A whole request, or, once the connection has ended, whatever came (a head with a short body, or PARTIAL).
    static func parse(_ buf: Data, ended: Bool) -> RecordedRequest? {
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else {
            guard ended, !buf.isEmpty else { return nil }
            return RecordedRequest(method: "PARTIAL", target: "", path: "", query: [:], headers: [:], body: buf)
        }
        let head = String(decoding: buf[buf.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.isEmpty ? "" : lines.removeFirst()
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        let available = buf.endIndex - end.upperBound
        guard available >= length || ended else { return nil }
        let body = Data(buf[end.upperBound..<(end.upperBound + min(length, available))])
        let parts = first.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : ""
        let target = parts.count > 1 ? String(parts[1]) : ""
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return RecordedRequest(method: method, target: target, path: comps?.path ?? target, query: query, headers: headers, body: body)
    }
}
