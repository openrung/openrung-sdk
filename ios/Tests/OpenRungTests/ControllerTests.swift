// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import XCTest
@testable import OpenRung

final class ControllerTests: XCTestCase {
    private var core: FakeCore!
    private var platform: FakePlatform!
    private var loads = 0
    private var controller: Controller!

    override func setUp() {
        core = FakeCore()
        platform = FakePlatform()
        loads = 0
        controller = Controller(loadCore: { [unowned self] in
            loads += 1
            return core
        })
    }

    private func config(
        _ mode: OpenRungMode = .auto, hosts: [String] = ["api.example.org"],
        logger: (@Sendable (String) -> Void)? = nil
    ) -> OpenRungConfig {
        OpenRungConfig(hosts: hosts, mode: mode, logger: logger)
    }

    func testStartConfiguresTheCoreThenSendsTheNetworkBaseline() throws {
        XCTAssertTrue(try controller.start(config(hosts: ["api.example.org", "*.cdn.example.org"]), platform: platform))

        XCTAssertEqual(core.starts, [FakeCore.Start(
            hosts: ["api.example.org", "*.cdn.example.org"], mode: "auto", brokerURL: "",
            stateDirectory: "/state", disableTelemetry: false
        )])
        XCTAssertEqual(core.events, ["start auto", "network up wifi"])
    }

    func testLaterNetworkChangesAreForwarded() throws {
        _ = try controller.start(config(), platform: platform)
        platform.watches[0].send("cellular")
        platform.watches[0].send(up: false, "")

        XCTAssertEqual(core.events, ["start auto", "network up wifi", "network up cellular", "network down "])
    }

    func testEveryModeAndTheBrokerOverrideReachTheCore() throws {
        for mode in OpenRungMode.allCases {
            var config = config(mode)
            config.brokerURL = "https://broker.example"
            _ = try controller.start(config, platform: platform)
        }
        XCTAssertEqual(core.starts.map(\.mode), ["auto", "always", "off"])
        XCTAssertEqual(Set(core.starts.map(\.brokerURL)), ["https://broker.example"])
    }

    func testTelemetryIsOnUnlessTheConfigurationTurnsItOff() throws {
        _ = try controller.start(config(), platform: platform)
        var quiet = config()
        quiet.telemetry = false
        _ = try controller.start(quiet, platform: platform)

        XCTAssertEqual(core.starts.map(\.disableTelemetry), [false, true])
    }

    func testStatesFollowTheCore() async throws {
        XCTAssertEqual(controller.state, .idle)
        var states = controller.states().makeAsyncIterator()
        let first = await states.next()
        XCTAssertEqual(first, .idle)

        _ = try controller.start(config(), platform: platform)
        for wire in ["connecting", "relayed", "not a state", "failed"] {
            core.host?.onState(wire)
        }
        controller.stop()

        var seen: [OpenRungState] = []
        for _ in 0..<5 {
            if let state = await states.next() { seen.append(state) }
        }
        XCTAssertEqual(seen, [.direct, .connecting, .relayed, .failed, .idle])
        XCTAssertEqual(controller.state, .idle)
    }

    func testAStreamOpenedLaterStartsFromTheCurrentState() async throws {
        _ = try controller.start(config(), platform: platform)
        core.host?.onState("relayed")

        var states = controller.states().makeAsyncIterator()
        let first = await states.next()
        XCTAssertEqual(first, .relayed)
    }

    func testARestartReplacesTheNetworkWatchAndSendsANewBaseline() throws {
        _ = try controller.start(config(), platform: platform)
        platform.baseline = "cellular"
        _ = try controller.start(config(.always), platform: platform)

        XCTAssertTrue(platform.watches[0].closed)
        XCTAssertFalse(platform.watches[1].closed)
        // Whatever the old watch still had cannot land after the new one's baseline.
        platform.watches[0].send("stale")
        XCTAssertEqual(core.events, ["start auto", "network up wifi", "start always", "network up cellular"])
    }

    func testARefusedConfigurationThrowsAndLeavesTheRunningOneAlone() throws {
        _ = try controller.start(config(), platform: platform)
        core.refuse = "declared host \"*.org\" would match a whole top-level domain"

        XCTAssertThrowsError(try controller.start(config(hosts: ["*.org"]), platform: platform)) { error in
            XCTAssertEqual(
                (error as? OpenRungConfigurationError)?.reason,
                "declared host \"*.org\" would match a whole top-level domain"
            )
            XCTAssertEqual(error.localizedDescription, "declared host \"*.org\" would match a whole top-level domain")
        }
        // The first start's watch and declared hosts are still the ones in force.
        XCTAssertEqual(platform.watches.count, 1)
        XCTAssertFalse(platform.watches[0].closed)
        XCTAssertTrue(controller.declares("api.example.org"))
        XCTAssertFalse(controller.declares("x.org"))
    }

    func testStopEndsTheWatchAndTheCore() throws {
        _ = try controller.start(config(), platform: platform)
        controller.stop()

        XCTAssertTrue(platform.watches[0].closed)
        XCTAssertEqual(core.events.last, "stop")
        platform.watches[0].send("late")
        XCTAssertEqual(core.events.last, "stop")
    }

    func testLogLinesReachTheConfiguredLoggerInOrderOnAQueueOfItsOwn() throws {
        let lines = Collected<String>()
        let onCallersThread = Collected<Bool>()
        let caller = ObjectIdentifier(Thread.current)
        _ = try controller.start(config(logger: { line in
            onCallersThread.add(ObjectIdentifier(Thread.current) == caller)
            lines.add(line)
        }), platform: platform)

        for index in 0..<50 {
            core.host?.onLog("line \(index)")
        }
        eventually("the log lines") { lines.values.count == 50 }
        XCTAssertEqual(lines.values, (0..<50).map { "line \($0)" })
        XCTAssertFalse(onCallersThread.values.contains(true))
    }

    func testWithoutALoggerLogLinesAreDropped() throws {
        _ = try controller.start(config(), platform: platform)
        core.host?.onLog("nobody listens")
    }

    /// The core logs from inside the calls that produce the lines, and some of those calls are
    /// made while the controller holds its lock. A logger that calls back into the SDK must
    /// not wait for that lock for ever.
    func testALoggerThatCallsBackIntoTheSDKCannotBlockTheCallItIsLoggedFrom() throws {
        let called = Collected<String>()
        let controller = controller!
        let platform = platform!
        core.logDuringStart = "starting"
        let logger: @Sendable (String) -> Void = { line in
            controller.stop()
            called.add(line)
        }

        let started = expectation(description: "start returns")
        DispatchQueue.global().async {
            _ = try? controller.start(OpenRungConfig(hosts: ["api.example.org"], logger: logger), platform: platform)
            started.fulfill()
        }
        wait(for: [started], timeout: 5)
        eventually("the logger") { called.values == ["starting"] }
        XCTAssertEqual(core.events.last, "stop")
    }

    func testTheCoreSignsWithTheInstallationKey() throws {
        let key = P256.Signing.PrivateKey()
        let secKey = try XCTUnwrap(SecKeyCreateWithData(
            key.x963Representation as CFData,
            [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            ] as CFDictionary,
            nil
        ))
        platform = FakePlatform(key: InstallationKey(source: { secKey }))
        _ = try controller.start(config(), platform: platform)
        let host = try XCTUnwrap(core.host)

        let spki = try host.publicKey()
        XCTAssertEqual(spki, key.publicKey.derRepresentation)

        let digest = Data(SHA256.hash(data: Data("challenge".utf8)))
        let signature = try host.sign(digest)
        XCTAssertEqual(signature.count, 64)
        XCTAssertTrue(key.publicKey.isValidSignature(
            try P256.Signing.ECDSASignature(rawRepresentation: signature),
            for: SHA256.hash(data: Data("challenge".utf8))
        ))
    }

    func testTheProxyIsTheCoresAndTheCoreIsSetUpOnce() throws {
        XCTAssertEqual(loads, 0)
        let proxy = try XCTUnwrap(controller.proxy())
        XCTAssertEqual(proxy, OpenRungProxy(host: "127.0.0.1", port: 4321, username: "user", password: "secret"))
        _ = controller.proxy()
        _ = try controller.start(config(), platform: platform)
        _ = try controller.start(config(), platform: platform)
        XCTAssertEqual(loads, 1)
    }

    func testTheHelperUsesTheProxyOnlyWhileARelayCouldBeUsed() throws {
        // Never started: nothing, and asking does not set the core up.
        XCTAssertNil(controller.routing())
        XCTAssertTrue(controller.proxyConfigurations().isEmpty)
        XCTAssertFalse(controller.declares("api.example.org"))
        XCTAssertEqual(loads, 0)

        // Not even with the core set up: only a start makes it route.
        _ = controller.proxy()
        XCTAssertTrue(controller.proxyConfigurations().isEmpty)

        for mode in [OpenRungMode.auto, .always] {
            _ = try controller.start(config(mode), platform: platform)
            XCTAssertEqual(controller.routing()?.proxy.port, 4321)
            XCTAssertEqual(controller.proxyConfigurations().count, 1, "\(mode)")
            XCTAssertTrue(controller.declares("API.example.org."))
            XCTAssertFalse(controller.declares("other.example.org"))
        }

        _ = try controller.start(config(.off), platform: platform)
        XCTAssertNil(controller.routing())
        XCTAssertTrue(controller.proxyConfigurations().isEmpty)
        XCTAssertFalse(controller.declares("api.example.org"))

        _ = try controller.start(config(), platform: platform)
        XCTAssertEqual(controller.proxyConfigurations().count, 1)
        controller.stop()
        XCTAssertNil(controller.routing())
        XCTAssertTrue(controller.proxyConfigurations().isEmpty)
        XCTAssertFalse(controller.declares("api.example.org"))
    }

    func testTheProxyConfigurationNamesTheDeclaredHostsAndNeverFailsOver() throws {
        _ = try controller.start(config(hosts: ["API.example.org", "*.cdn.example.org"]), platform: platform)
        let configuration = try XCTUnwrap(controller.proxyConfigurations().first)

        XCTAssertEqual(configuration.matchDomains, ["api.example.org", "cdn.example.org"])
        XCTAssertFalse(configuration.allowFailover)
    }

    func testReportFailureReachesASetUpCoreAndNeverSetsOneUp() throws {
        controller.reportFailure(host: "api.example.org")
        XCTAssertEqual(loads, 0)

        _ = try controller.start(config(), platform: platform)
        controller.reportFailure(host: "api.example.org")
        XCTAssertEqual(core.reported, ["api.example.org"])
    }

    func testACoreThatCannotBeSetUpLeavesTheApplicationAlone() throws {
        var attempts = 0
        let controller = Controller(loadCore: {
            attempts += 1
            throw CocoaError(.featureUnsupported)
        })

        XCTAssertFalse(try controller.start(config(), platform: platform))
        XCTAssertFalse(try controller.start(config(.always), platform: platform))
        XCTAssertEqual(attempts, 1, "a failure is final")
        XCTAssertEqual(platform.warnings.count, 2)
        XCTAssertNil(controller.proxy())
        XCTAssertNil(controller.routing())
        XCTAssertTrue(controller.proxyConfigurations().isEmpty)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(platform.watches.isEmpty)
        controller.reportFailure(host: "api.example.org")
        controller.stop()

        let untouched = URLSessionConfiguration.ephemeral
        XCTAssertTrue(untouched.openRung(with: controller).proxyConfigurations.isEmpty)
    }
}
