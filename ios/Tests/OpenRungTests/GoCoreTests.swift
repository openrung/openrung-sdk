// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Network
import XCTest
@testable import OpenRung

/// The wrapper with the real Go core, in modes that contact nothing outside this machine: the
/// backend is a server in the test process, reached by a name that resolves to loopback.
///
/// Every request to a declared host here must succeed on the direct path. One that failed
/// would make the core look for a relay, and with it contact the real service.
final class GoCoreTests: XCTestCase {
    private var server: LocalServer!
    private let host = "api.localhost"

    /// Records, for each finished task, whether its connection went through a proxy.
    private final class Paths: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let proxied = Collected<Bool>()

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            proxied.add(metrics.transactionMetrics.last?.isProxyConnection ?? false)
        }
    }

    override func setUpWithError() throws {
        server = try LocalServer(body: "from the backend")
    }

    override func tearDown() {
        OpenRung.stop()
        // The core reports its states a moment after the call that caused them.
        eventually("the idle state") { OpenRung.state == .idle }
    }

    private var url: String { "http://\(host):\(server.port)/" }

    private func start(_ mode: OpenRungMode, hosts: [String]? = nil) throws {
        XCTAssertTrue(try OpenRung.start(OpenRungConfig(hosts: hosts ?? [host], mode: mode, telemetry: false)))
    }

    private func session(_ paths: Paths) -> URLSession {
        URLSession(configuration: URLSessionConfiguration.ephemeral.openRung(), delegate: paths, delegateQueue: nil)
    }

    func testTheCoreLoadsAndBindsItsProxy() throws {
        let proxy = try XCTUnwrap(OpenRung.proxy)
        XCTAssertEqual(proxy.host, "127.0.0.1")
        XCTAssertGreaterThan(proxy.port, 0)
        XCTAssertEqual(proxy.username.count, 32)
        XCTAssertEqual(proxy.password.count, 32)
        XCTAssertEqual(OpenRung.proxy, proxy, "one proxy for the life of the process")
        XCTAssertFalse(GoCore.version.isEmpty)
        XCTAssertTrue(OpenRung.proxyConfigurations.isEmpty)
    }

    func testARequestGoesThroughTheHelperAndTheRealProxy() async throws {
        try start(.auto)
        eventually("the direct state") { OpenRung.state == .direct }
        let paths = Paths()

        let outcome = await session(paths).outcome(of: url + "hello")

        XCTAssertEqual(outcome.body, "from the backend", "\(outcome)")
        XCTAssertEqual(server.requests, ["GET /hello HTTP/1.1"])
        eventually("the task's metrics") { !paths.proxied.values.isEmpty }
        XCTAssertEqual(paths.proxied.values, [true])
        // The direct path worked, so no relay was wanted and nothing outside was contacted.
        XCTAssertEqual(OpenRung.state, .direct)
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
            let outcome = await URLSession(configuration: session).outcome(of: url)
            XCTAssertNotNil(outcome.error, "\(outcome)")
        }
        XCTAssertTrue(server.requests.isEmpty, "the proxy opened a connection for a client it does not know")
    }

    func testAnUndeclaredHostNeverTouchesTheProxy() async throws {
        try start(.auto, hosts: ["api.example.org"])
        let paths = Paths()

        let outcome = await session(paths).outcome(of: url)

        XCTAssertEqual(outcome.body, "from the backend")
        eventually("the task's metrics") { !paths.proxied.values.isEmpty }
        XCTAssertEqual(paths.proxied.values, [false])
    }

    /// A session keeps the proxy configuration it was created with. One that outlives the
    /// SDK's routing must keep working: the proxy is there for the life of the process and
    /// opens everything direct once the SDK is stopped, off, or no longer declares the host.
    func testASessionCreatedWhileRoutingOutlivesStopOffAndOtherHosts() async throws {
        try start(.auto)
        let paths = Paths()
        let session = session(paths)
        let before = await session.outcome(of: url + "started")
        XCTAssertEqual(before.body, "from the backend")

        OpenRung.stop()
        eventually("the idle state") { OpenRung.state == .idle }
        let stopped = await session.outcome(of: url + "stopped")
        XCTAssertEqual(stopped.body, "from the backend", "\(stopped)")
        XCTAssertTrue(URLSessionConfiguration.ephemeral.openRung().proxyConfigurations.isEmpty)

        try start(.off)
        eventually("the direct state") { OpenRung.state == .direct }
        let off = await session.outcome(of: url + "off")
        XCTAssertEqual(off.body, "from the backend", "\(off)")
        XCTAssertTrue(URLSessionConfiguration.ephemeral.openRung().proxyConfigurations.isEmpty)

        try start(.auto, hosts: ["api.example.org"])
        let undeclared = await session.outcome(of: url + "undeclared")
        XCTAssertEqual(undeclared.body, "from the backend", "\(undeclared)")
        XCTAssertEqual(OpenRung.state, .direct)

        XCTAssertEqual(server.requests, [
            "GET /started HTTP/1.1", "GET /stopped HTTP/1.1", "GET /off HTTP/1.1", "GET /undeclared HTTP/1.1",
        ])
        // The old session went through the loopback proxy every time.
        eventually("the tasks' metrics") { paths.proxied.values.count == 4 }
        XCTAssertEqual(paths.proxied.values, [true, true, true, true])

        // A session created now is left alone for this host.
        let fresh = Paths()
        let later = await self.session(fresh).outcome(of: url + "fresh")
        XCTAssertEqual(later.body, "from the backend")
        eventually("the task's metrics") { !fresh.proxied.values.isEmpty }
        XCTAssertEqual(fresh.proxied.values, [false])
    }

    func testRefusedConfigurationsThrowAndKeepTheEarlierOne() throws {
        try start(.auto)
        for hosts in [[], ["*.org"], ["192.0.2.1"], ["https://api.example.org"], ["api.example.org:443"], ["exa mple.org"]] {
            XCTAssertThrowsError(try OpenRung.start(OpenRungConfig(hosts: hosts, telemetry: false)), "\(hosts)") { error in
                XCTAssertTrue(error is OpenRungConfigurationError, "\(error)")
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
        XCTAssertEqual(OpenRung.state, .direct)
        XCTAssertEqual(OpenRung.proxyConfigurations.first?.matchDomains, [host])
    }

    func testStatesAreDeliveredFromTheCore() async throws {
        var states = OpenRung.states.makeAsyncIterator()
        let idle = await states.next()
        XCTAssertEqual(idle, .idle)

        try start(.auto)
        let direct = await states.next()
        XCTAssertEqual(direct, .direct)

        OpenRung.stop()
        let stopped = await states.next()
        XCTAssertEqual(stopped, .idle)
    }

    func testLogLinesReachTheLogger() throws {
        let lines = Collected<String>()
        XCTAssertTrue(try OpenRung.start(OpenRungConfig(hosts: [host], mode: .auto, telemetry: false) { lines.add($0) }))
        // The network baseline is the first thing the core has to say.
        eventually("a log line") { !lines.values.isEmpty }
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
