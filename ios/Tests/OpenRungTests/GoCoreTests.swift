// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Network
import XCTest
@testable import OpenRung

/// The real Go core's loopback proxy with its engine out of reach. The proxy is the real one;
/// `start` and `stop` are answered here and never reach the Go core, so the core has no
/// session: its proxy opens every connection direct, exactly as after `Stop`, and cannot look
/// for a relay whatever happens to a connection.
///
/// Tests must not start the real core in a mode that can use a relay. A declared host whose
/// direct connection failed there (a name that does not resolve on the machine running the
/// tests is enough) would make the core contact the real service.
final class ProxyOnlyCore: Core, @unchecked Sendable {
    private let real: GoCore
    private let lock = NSLock()
    private var host: CoreHost?

    init() throws {
        real = try GoCore()
    }

    var proxyHost: String { real.proxyHost }
    var proxyPort: Int { real.proxyPort }
    var proxyUsername: String { real.proxyUsername }
    var proxyPassword: String { real.proxyPassword }

    func start(
        hosts: [String], mode: String, brokerURL: String, stateDirectory: String,
        disableTelemetry: Bool, host: CoreHost
    ) throws {
        lock.withLock { self.host = host }
        host.onState("direct")
    }

    func stop() {
        lock.withLock { host }?.onState("idle")
    }

    func reportFailure(_ host: String) {}

    func updateNetworkState(up: Bool, fingerprint: String) {}
}

/// The wrapper with the real Go core. Nothing here can contact anything outside this machine:
/// the real core is started in "off" only, and its proxy is exercised through `ProxyOnlyCore`.
/// The backend is a server in the test process.
final class GoCoreTests: XCTestCase {
    private var server: LocalServer!
    private var controller: Controller!
    private let platform = FakePlatform()

    /// A name that resolves to this machine. The proxy is handed names and resolves them
    /// itself, and the system sends `localhost` itself around any proxy, so the tests need
    /// another one. Not every machine resolves it; CI adds it to the hosts file.
    private static let loopbackName = "api.localhost"

    /// Records, for each finished task, whether its connection went through a proxy.
    private final class Paths: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let proxied = Collected<Bool>()

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            proxied.add(metrics.transactionMetrics.last?.isProxyConnection ?? false)
        }
    }

    override func setUpWithError() throws {
        server = try LocalServer(body: "from the backend")
        controller = Controller(loadCore: { try ProxyOnlyCore() })
    }

    override func tearDown() {
        OpenRung.stop()
        // The core reports its states a moment after the call that caused them.
        eventually("the idle state") { OpenRung.state == .idle }
    }

    /// The backend's URL by name, or a skip where the name does not resolve to this machine.
    private func namedURL() throws -> String {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(Self.loopbackName, nil, &hints, &result) == 0, let first = result else {
            throw XCTSkip("\(Self.loopbackName) does not resolve on this machine; add it to the hosts file as 127.0.0.1")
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
            throw XCTSkip("\(Self.loopbackName) does not resolve to this machine")
        }
        return "http://\(Self.loopbackName):\(server.port)/"
    }

    private func route(_ hosts: [String], mode: OpenRungMode = .auto) throws {
        XCTAssertTrue(try controller.start(OpenRungConfig(hosts: hosts, mode: mode, telemetry: false), platform: platform))
    }

    private func session(_ paths: Paths) -> URLSession {
        URLSession(
            configuration: URLSessionConfiguration.ephemeral.openRung(with: controller),
            delegate: paths, delegateQueue: nil
        )
    }

    func testTheCoreLoadsAndBindsItsProxy() throws {
        let proxy = try XCTUnwrap(OpenRung.proxy)
        XCTAssertEqual(proxy.host, "127.0.0.1")
        XCTAssertGreaterThan(proxy.port, 0)
        XCTAssertEqual(proxy.username.count, 32)
        XCTAssertEqual(proxy.password.count, 32)
        XCTAssertEqual(OpenRung.proxy, proxy, "one proxy for the life of the process")
        XCTAssertEqual(controller.proxy(), proxy, "one Go core for the process")
        XCTAssertFalse(GoCore.version.isEmpty)
        XCTAssertTrue(OpenRung.proxyConfigurations.isEmpty)
    }

    func testARequestGoesThroughTheHelperAndTheRealProxy() async throws {
        let url = try namedURL()
        try route([Self.loopbackName])
        let paths = Paths()

        let outcome = await session(paths).outcome(of: url + "hello")

        XCTAssertEqual(outcome.body, "from the backend", "\(outcome)")
        XCTAssertEqual(server.requests, ["GET /hello HTTP/1.1"])
        eventually("the task's metrics") { !paths.proxied.values.isEmpty }
        XCTAssertEqual(paths.proxied.values, [true])
    }

    func testTheProxyRefusesAClientWithoutTheCredentials() async throws {
        let proxy = try XCTUnwrap(OpenRung.proxy)
        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(proxy.host), port: try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(proxy.port)))
        )
        let wrong = ProxyConfiguration(httpCONNECTProxy: endpoint)
        wrong.applyCredential(username: proxy.username, password: "not the password")
        for configuration in [ProxyConfiguration(httpCONNECTProxy: endpoint), wrong] {
            let session = URLSessionConfiguration.ephemeral
            session.proxyConfigurations = [configuration]
            // By name: the system sends loopback addresses around any proxy. Whether the name
            // resolves does not matter, the proxy must refuse before it looks at the destination.
            let outcome = await URLSession(configuration: session)
                .outcome(of: "http://\(Self.loopbackName):\(server.port)/")
            XCTAssertNotNil(outcome.error, "\(outcome)")
        }
        XCTAssertTrue(server.requests.isEmpty, "the proxy opened a connection for a client it does not know")
    }

    func testAnUndeclaredDestinationNeverTouchesTheProxy() async throws {
        let url = try namedURL()
        try route(["api.example.org"])
        let paths = Paths()

        let outcome = await session(paths).outcome(of: url)

        XCTAssertEqual(outcome.body, "from the backend", "\(outcome)")
        eventually("the task's metrics") { !paths.proxied.values.isEmpty }
        XCTAssertEqual(paths.proxied.values, [false])
    }

    /// A session keeps the proxy configuration it was created with. One that outlives the
    /// SDK's routing must keep working: the proxy is there for the life of the process and
    /// opens everything direct while the core has no session, which is its condition after a
    /// stop. (That the core drops its session on Stop, and routes by the new configuration
    /// after a restart, is tested where the core lives.)
    func testASessionCreatedWhileRoutingOutlivesStopOffAndOtherHosts() async throws {
        let url = try namedURL()
        try route([Self.loopbackName])
        let paths = Paths()
        let session = session(paths)
        let before = await session.outcome(of: url + "started")
        XCTAssertEqual(before.body, "from the backend", "\(before)")

        controller.stop()
        XCTAssertEqual(controller.state, .idle)
        let stopped = await session.outcome(of: url + "stopped")
        XCTAssertEqual(stopped.body, "from the backend", "\(stopped)")
        XCTAssertTrue(URLSessionConfiguration.ephemeral.openRung(with: controller).proxyConfigurations.isEmpty)

        try route([Self.loopbackName], mode: .off)
        let off = await session.outcome(of: url + "off")
        XCTAssertEqual(off.body, "from the backend", "\(off)")
        XCTAssertTrue(URLSessionConfiguration.ephemeral.openRung(with: controller).proxyConfigurations.isEmpty)

        try route(["api.example.org"])
        let undeclared = await session.outcome(of: url + "undeclared")
        XCTAssertEqual(undeclared.body, "from the backend", "\(undeclared)")

        XCTAssertEqual(server.requests, [
            "GET /started HTTP/1.1", "GET /stopped HTTP/1.1", "GET /off HTTP/1.1", "GET /undeclared HTTP/1.1",
        ])
        // The old session went through the loopback proxy every time.
        eventually("the tasks' metrics") { paths.proxied.values.count == 4 }
        XCTAssertEqual(paths.proxied.values, [true, true, true, true])

        // A session created now is left alone for this host.
        let fresh = Paths()
        let later = await self.session(fresh).outcome(of: url + "fresh")
        XCTAssertEqual(later.body, "from the backend", "\(later)")
        eventually("the task's metrics") { !fresh.proxied.values.isEmpty }
        XCTAssertEqual(fresh.proxied.values, [false])
    }

    // MARK: The real core, started in "off"

    func testRefusedConfigurationsThrowAndKeepTheEarlierOne() throws {
        XCTAssertTrue(try OpenRung.start(OpenRungConfig(hosts: ["api.example.org"], mode: .off, telemetry: false)))
        eventually("the direct state") { OpenRung.state == .direct }
        for hosts in [["*.org"], ["192.0.2.1"], ["https://api.example.org"], ["api.example.org:443"], ["exa mple.org"]] {
            let refused = OpenRungConfig(hosts: hosts, mode: .off, telemetry: false)
            XCTAssertThrowsError(try OpenRung.start(refused), "\(hosts)") { error in
                XCTAssertTrue(error is OpenRungConfigurationError, "\(error)")
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
        XCTAssertEqual(OpenRung.state, .direct)
    }

    func testStatesAreDeliveredFromTheCore() async throws {
        var states = OpenRung.states.makeAsyncIterator()
        let idle = await states.next()
        XCTAssertEqual(idle, .idle)

        XCTAssertTrue(try OpenRung.start(OpenRungConfig(hosts: ["api.example.org"], mode: .off, telemetry: false)))
        let direct = await states.next()
        XCTAssertEqual(direct, .direct)
        XCTAssertTrue(OpenRung.proxyConfigurations.isEmpty, "off never routes")

        OpenRung.stop()
        let stopped = await states.next()
        XCTAssertEqual(stopped, .idle)
    }

    /// The key the SDK enrols with, in the simulator's keychain: created once, found again, and
    /// its signatures verify against the public key it hands out.
    func testTheKeychainKeyIsStableAndItsSignaturesVerify() throws {
        let first: InstallationKey
        let spki: Data
        do {
            first = InstallationKey.keychain()
            spki = try first.publicKey()
        } catch let error as InstallationKeyError where error.localizedDescription.contains("-34018") {
            throw XCTSkip("this test process has no keychain: \(error.localizedDescription)")
        }
        XCTAssertEqual(try InstallationKey.keychain().publicKey(), spki, "a second load found another key")

        let message = Data("a broker challenge".utf8)
        let signature = try first.sign(Data(SHA256.hash(data: message)))
        let publicKey = try P256.Signing.PublicKey(derRepresentation: spki)
        XCTAssertTrue(publicKey.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: signature), for: message))
    }

    func testTheStateDirectoryIsPrivateAndNotBackedUp() throws {
        let path = ApplePlatform.shared.stateDirectory()
        XCTAssertTrue(path.hasSuffix("/Application Support/openrung-sdk"), path)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }
}
