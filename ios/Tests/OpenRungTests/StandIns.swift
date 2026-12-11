// SPDX-License-Identifier: MPL-2.0

import Foundation
import Network
import XCTest

/// One loopback listener that hands each connection to a handler.
class LoopbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "org.openrung.sdk.tests.listener")
    let port: Int

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { _ in }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard let bound = listener.port else {
            throw CocoaError(.featureUnsupported)
        }
        port = Int(bound.rawValue)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.serve(connection)
        }
    }

    func serve(_ connection: NWConnection) {
        connection.cancel()
    }

    deinit {
        listener.cancel()
    }

    /// Reads up to the end of an HTTP head and returns it, or nil when the client went away.
    func readHead(_ connection: NWConnection, buffered: Data = Data(), then: @escaping (String?) -> Void) {
        if let end = buffered.range(of: Data("\r\n\r\n".utf8)) {
            then(String(decoding: buffered[..<end.lowerBound], as: UTF8.self))
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            guard let self, let data, !data.isEmpty, error == nil else {
                then(nil)
                return
            }
            self.readHead(connection, buffered: buffered + data, then: then)
        }
    }

    func send(_ connection: NWConnection, _ text: String, close: Bool, then: (() -> Void)? = nil) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in
            if close { connection.cancel() }
            then?()
        })
    }

    static func response(_ status: Int, headers: [String] = [], body: String = "") -> String {
        var lines = ["HTTP/1.1 \(status) Stand-in"]
        lines += headers
        lines += ["Content-Length: \(body.utf8.count)", "Connection: close", "", body]
        return lines.joined(separator: "\r\n")
    }
}

/// A plain-HTTP server on loopback that answers every request the same way and remembers the
/// request lines it saw.
final class LocalServer: LoopbackListener, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [String] = []
    let body: String

    init(body: String = "ok") throws {
        self.body = body
        try super.init()
    }

    var requests: [String] { lock.withLock { _requests } }

    override func serve(_ connection: NWConnection) {
        readHead(connection) { [weak self] head in
            guard let self, let head else {
                connection.cancel()
                return
            }
            self.lock.withLock { self._requests.append(head.components(separatedBy: "\r\n")[0]) }
            self.send(connection, Self.response(200, body: self.body), close: true)
        }
    }
}

/// A stand-in for the SDK's loopback proxy, in the test process: it requires the credentials
/// the way the real one does, records every `CONNECT`, and plays the destination itself.
final class StandInProxy: LoopbackListener, @unchecked Sendable {
    enum Answer {
        /// Answer `CONNECT` with this status and close.
        case refuse(Int)
        /// Open the connection, then answer one plain-HTTP request with this body.
        case serve(String)
        /// Open the connection, then answer one plain-HTTP request with a redirect to this URL.
        case redirect(String)
        /// Open the connection, then answer the client's first bytes with bytes that are not
        /// TLS, so its handshake fails.
        case notTLS
    }

    struct Connect: Equatable {
        let target: String
        let authorized: Bool
    }

    static let username = "user"
    static let password = "secret"

    private let lock = NSLock()
    private var _connects: [Connect] = []
    private var _requests: [String] = []
    private var _answer: (String) -> Answer = { _ in .refuse(502) }

    /// What to do with an authorized `CONNECT`, by its target (`host:port`).
    var answer: (String) -> Answer {
        get { lock.withLock { _answer } }
        set { lock.withLock { _answer = newValue } }
    }

    /// Every `CONNECT` that arrived, with or without the credentials.
    var connects: [Connect] { lock.withLock { _connects } }

    /// The targets of the `CONNECT`s that carried the credentials, in order.
    var targets: [String] { connects.filter(\.authorized).map(\.target) }

    /// The request lines of the plain-HTTP requests served inside opened connections.
    var requests: [String] { lock.withLock { _requests } }

    override func serve(_ connection: NWConnection) {
        readHead(connection) { [weak self] head in
            guard let self, let head else {
                connection.cancel()
                return
            }
            let lines = head.components(separatedBy: "\r\n")
            let parts = lines[0].split(separator: " ")
            guard parts.count == 3, parts[0] == "CONNECT" else {
                self.send(connection, Self.response(405), close: true)
                return
            }
            let target = String(parts[1])
            let expected = "Basic " + Data("\(Self.username):\(Self.password)".utf8).base64EncodedString()
            let authorized = lines.dropFirst().contains {
                $0.lowercased().hasPrefix("proxy-authorization:") &&
                    $0.dropFirst("proxy-authorization:".count).trimmingCharacters(in: .whitespaces) == expected
            }
            self.lock.withLock { self._connects.append(Connect(target: target, authorized: authorized)) }
            guard authorized else {
                self.send(
                    connection,
                    Self.response(407, headers: ["Proxy-Authenticate: Basic realm=\"openrung\""]),
                    close: true
                )
                return
            }
            switch self.answer(target) {
            case .refuse(let status):
                self.send(connection, Self.response(status), close: true)
            case .serve(let body):
                self.open(connection) { Self.response(200, body: body) }
            case .redirect(let location):
                self.open(connection) { Self.response(302, headers: ["Location: \(location)"]) }
            case .notTLS:
                self.send(connection, "HTTP/1.1 200 Connection established\r\n\r\n", close: false) {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                        self.send(connection, String(repeating: "this is not a TLS record ", count: 8), close: true)
                    }
                }
            }
        }
    }

    private func open(_ connection: NWConnection, response: @escaping () -> String) {
        send(connection, "HTTP/1.1 200 Connection established\r\n\r\n", close: false) {
            self.readHead(connection) { head in
                guard let head else {
                    connection.cancel()
                    return
                }
                self.lock.withLock { self._requests.append(head.components(separatedBy: "\r\n")[0]) }
                self.send(connection, response(), close: true)
            }
        }
    }
}

/// What a request ended in, for tests that expect either outcome.
enum Outcome {
    case answered(Int, String)
    case failed(NSError)

    var error: NSError? {
        if case .failed(let error) = self { return error }
        return nil
    }

    var body: String? {
        if case .answered(_, let body) = self { return body }
        return nil
    }
}

extension URLSession {
    func outcome(of url: String) async -> Outcome {
        var request = URLRequest(url: URL(string: url)!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await data(for: request)
            return .answered((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
        } catch {
            return .failed(error as NSError)
        }
    }
}

/// A name that resolves to this machine, for tests that need a destination with a name: the
/// proxy is handed names and resolves them itself, and the system sends `localhost` itself and
/// loopback addresses around any proxy. Not every machine resolves it; CI adds it to the hosts
/// file.
enum LoopbackName {
    static let name = "api.localhost"

    /// Skips the test where the name does not resolve to this machine.
    static func require() throws {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &result) == 0, let first = result else {
            throw XCTSkip("\(name) does not resolve on this machine; add it to the hosts file as 127.0.0.1")
        }
        defer { freeaddrinfo(result) }
        var loopback = false
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            if current.pointee.ai_family == AF_INET {
                current.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    loopback = loopback || UInt32(bigEndian: $0.pointee.sin_addr.s_addr) >> 24 == 127
                }
            }
            entry = current.pointee.ai_next
        }
        guard loopback else {
            throw XCTSkip("\(name) does not resolve to this machine")
        }
    }
}
