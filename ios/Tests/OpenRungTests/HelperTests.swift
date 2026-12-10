// SPDX-License-Identifier: MPL-2.0

import Network
import XCTest
@testable import OpenRung

/// The helper on a real `URLSession`, between a stand-in for the SDK's proxy and names that do
/// not exist (`.invalid`), so a request that goes around the proxy fails its name lookup and
/// one that goes to it is answered by the stand-in.
final class HelperTests: XCTestCase {
    private var proxy: StandInProxy!
    private var core: FakeCore!
    private var controller: Controller!
    private let platform = FakePlatform()

    override func setUpWithError() throws {
        proxy = try StandInProxy()
        let core = FakeCore(proxyPort: proxy.port)
        self.core = core
        controller = Controller(loadCore: { core })
        _ = try controller.start(
            OpenRungConfig(hosts: ["api.example.invalid", "*.cdn.example.invalid"]), platform: platform
        )
    }

    private func session() -> URLSession {
        URLSession(configuration: URLSessionConfiguration.ephemeral.openRung(with: controller))
    }

    func testADeclaredHostGoesToTheProxyWithTheCredentials() async {
        proxy.answer = { _ in .serve("through the proxy") }

        let outcome = await session().outcome(of: "http://api.example.invalid/hello")

        XCTAssertEqual(outcome.body, "through the proxy", "\(outcome)")
        XCTAssertEqual(proxy.targets, ["api.example.invalid:80"])
        XCTAssertEqual(proxy.requests, ["GET /hello HTTP/1.1"])
    }

    /// The system asks without the credentials first and repeats the request with them when
    /// the proxy asks. Nothing is opened for a request without them.
    func testTheProxysChallengeIsAnsweredWithTheCredentials() async {
        proxy.answer = { _ in .serve("ok") }

        _ = await session().outcome(of: "http://api.example.invalid/")

        XCTAssertEqual(proxy.connects.last, StandInProxy.Connect(target: "api.example.invalid:80", authorized: true))
        XCTAssertEqual(proxy.connects.filter(\.authorized).count, 1)
    }

    /// Only connections to the declared hosts go to the proxy. This pins the system's matching
    /// rule as it was measured, so that a change in a later iOS shows up here.
    func testOnlyDeclaredHostsReachTheProxy() async {
        let session = session()
        let cases: [(String, Bool, String)] = [
            ("api.example.invalid", true, "declared"),
            ("API.Example.INVALID", true, "declared, another case"),
            ("a.cdn.example.invalid", true, "below a wildcard"),
            ("a.b.cdn.example.invalid", true, "further below a wildcard"),
            ("other.invalid", false, "not declared"),
            ("web.example.invalid", false, "beside a declared name"),
            ("notapi.example.invalid", false, "ends in a declared name, but not at a label"),
            ("api.example.invalid.other.invalid", false, "begins with a declared name"),
            // The system's rule is wider than the SDK's: it matches upwards and downwards.
            // These reach the proxy, and the core, which has the exact rule, opens them direct.
            ("cdn.example.invalid", true, "the wildcard's own suffix (system rule)"),
            ("x.api.example.invalid", true, "below an exact name (system rule)"),
            ("example.invalid", true, "above a declared name (system rule)"),
        ]
        for (host, reaches, why) in cases {
            let before = proxy.targets.count
            let outcome = await session.outcome(of: "https://\(host)/")
            XCTAssertNotNil(outcome.error, "\(host): nothing here can answer")
            let reached = proxy.targets.count > before
            XCTAssertEqual(reached, reaches, "\(host) (\(why))")
            if reached {
                XCTAssertEqual(proxy.targets.last?.lowercased(), "\(host.lowercased()):443")
            } else {
                // It was left to the system, which could not find the name.
                XCTAssertEqual(outcome.error?.code, NSURLErrorCannotFindHost, "\(host)")
            }
        }
    }

    /// An empty entry in the configuration, which the core ignores, must not turn into a rule
    /// that sends every host to the proxy.
    func testAnEmptyEntryDoesNotSendOtherHostsToTheProxy() async throws {
        _ = try controller.start(OpenRungConfig(hosts: ["api.example.invalid", " ", ""]), platform: platform)

        let other = await session().outcome(of: "https://other.invalid/")
        XCTAssertEqual(other.error?.code, NSURLErrorCannotFindHost, "\(other)")
        XCTAssertTrue(proxy.connects.isEmpty, "\(proxy.connects)")

        _ = await session().outcome(of: "https://api.example.invalid/")
        XCTAssertEqual(proxy.targets, ["api.example.invalid:443"])
    }

    func testNothingIsAppliedWhileStoppedOrOff() throws {
        let other = ProxyConfiguration(socksv5Proxy: .hostPort(host: "192.0.2.1", port: 1080))

        controller.stop()
        let stopped = URLSessionConfiguration.ephemeral
        stopped.proxyConfigurations = [other]
        XCTAssertEqual(stopped.openRung(with: controller).proxyConfigurations.map(\.debugDescription), [other.debugDescription])
        XCTAssertTrue(URLSessionConfiguration.ephemeral.openRung(with: controller).proxyConfigurations.isEmpty)

        _ = try controller.start(OpenRungConfig(hosts: ["api.example.invalid"], mode: .off), platform: platform)
        XCTAssertTrue(URLSessionConfiguration.ephemeral.openRung(with: controller).proxyConfigurations.isEmpty)

        // Started: the SDK's configuration replaces one set before.
        _ = try controller.start(OpenRungConfig(hosts: ["api.example.invalid"]), platform: platform)
        let started = URLSessionConfiguration.ephemeral
        started.proxyConfigurations = [other]
        let applied = started.openRung(with: controller).proxyConfigurations
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(applied.first?.matchDomains, ["api.example.invalid"])
    }

    func testAStoppedSDKLeavesRequestsToTheSystem() async {
        controller.stop()
        proxy.answer = { _ in .serve("through the proxy") }

        let outcome = await session().outcome(of: "http://api.example.invalid/")

        XCTAssertEqual(outcome.error?.code, NSURLErrorCannotFindHost)
        XCTAssertTrue(proxy.connects.isEmpty)
    }

    /// A connection the proxy refuses is the application's failure to handle. The helper never
    /// asks again, and the system does not fall back to a direct connection.
    func testARefusedConnectionIsPassedOnOnceAndNeverRetried() async {
        for status in [502, 504] {
            let before = proxy.targets.count
            proxy.answer = { _ in .refuse(status) }

            let outcome = await session().outcome(of: "https://api.example.invalid/\(status)")

            XCTAssertEqual(outcome.error?.domain, NSURLErrorDomain, "\(status)")
            // What the README tells an application to expect.
            XCTAssertEqual(outcome.error?.code, NSURLErrorNetworkConnectionLost, "\(status)")
            XCTAssertNotEqual(outcome.error?.code, NSURLErrorCannotFindHost, "\(status): it went around the proxy")
            // Long enough for a retry or a fallback to show itself.
            try? await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(proxy.targets.count, before + 1, "\(status)")
        }
        XCTAssertTrue(core.reported.isEmpty)
    }

    func testTheHelperSetsNothingButTheProxy() {
        let plain = URLSessionConfiguration.ephemeral
        let helped = URLSessionConfiguration.ephemeral.openRung(with: controller)

        XCTAssertEqual(helped.proxyConfigurations.count, 1)
        XCTAssertEqual(helped.timeoutIntervalForRequest, plain.timeoutIntervalForRequest)
        XCTAssertEqual(helped.timeoutIntervalForResource, plain.timeoutIntervalForResource)
        XCTAssertEqual(helped.waitsForConnectivity, plain.waitsForConnectivity)
        XCTAssertEqual(helped.requestCachePolicy, plain.requestCachePolicy)
        XCTAssertEqual(helped.allowsCellularAccess, plain.allowsCellularAccess)
        XCTAssertEqual(helped.allowsExpensiveNetworkAccess, plain.allowsExpensiveNetworkAccess)
        XCTAssertEqual(helped.allowsConstrainedNetworkAccess, plain.allowsConstrainedNetworkAccess)
        XCTAssertEqual(helped.httpMaximumConnectionsPerHost, plain.httpMaximumConnectionsPerHost)
        XCTAssertEqual(helped.httpShouldSetCookies, plain.httpShouldSetCookies)
        XCTAssertEqual(helped.networkServiceType, plain.networkServiceType)
        XCTAssertNil(helped.httpAdditionalHeaders)
        XCTAssertNil(helped.connectionProxyDictionary)
        XCTAssertNil(helped.protocolClasses?.first { String(describing: $0).contains("OpenRung") })
    }

    // MARK: Failure reports

    func testATLSHandshakeFailureIsReportedForADeclaredHost() async throws {
        proxy.answer = { _ in .notTLS }

        let outcome = await session().outcome(of: "https://api.example.invalid/")
        let error = try XCTUnwrap(outcome.error)
        XCTAssertEqual(error.code, NSURLErrorSecureConnectionFailed, "\(error)")
        XCTAssertTrue(core.reported.isEmpty, "the application has not passed the error on yet")

        controller.reportFailure(error)
        XCTAssertEqual(core.reported, ["api.example.invalid"])
    }

    /// The report names the host the failing connection was for.
    func testAfterARedirectTheReportNamesTheTarget() async throws {
        proxy.answer = { target in
            target.hasPrefix("api.") ? .redirect("https://a.cdn.example.invalid/moved") : .notTLS
        }

        let outcome = await session().outcome(of: "http://api.example.invalid/")
        let error = try XCTUnwrap(outcome.error, "\(outcome)")
        // The system may try a failed handshake once more by itself; the helper adds nothing.
        XCTAssertEqual(proxy.targets.first, "api.example.invalid:80")
        XCTAssertEqual(Set(proxy.targets.dropFirst()), ["a.cdn.example.invalid:443"])

        controller.reportFailure(error)
        XCTAssertEqual(core.reported, ["a.cdn.example.invalid"])
    }

    /// The SDK's proxy sees refusals, resets and silence itself. Only what happens inside TLS
    /// is invisible to it.
    func testOtherFailuresAreNotReported() async throws {
        proxy.answer = { _ in .refuse(502) }
        let refused = await session().outcome(of: "https://api.example.invalid/")
        controller.reportFailure(try XCTUnwrap(refused.error))

        let declared = URL(string: "https://api.example.invalid/")!
        func urlError(_ code: Int, _ url: URL? = declared) -> NSError {
            NSError(domain: NSURLErrorDomain, code: code, userInfo: url.map { [NSURLErrorFailingURLErrorKey: $0] } ?? [:])
        }
        for code in [
            NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
            NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorCancelled,
            NSURLErrorBadServerResponse, NSURLErrorClientCertificateRejected,
        ] {
            controller.reportFailure(urlError(code))
        }
        // A handshake failure, but not for a declared host, not over TLS, or with no URL.
        controller.reportFailure(urlError(NSURLErrorServerCertificateUntrusted, URL(string: "https://other.invalid/")))
        controller.reportFailure(urlError(NSURLErrorServerCertificateUntrusted, URL(string: "https://cdn.example.invalid/")))
        controller.reportFailure(urlError(NSURLErrorSecureConnectionFailed, URL(string: "http://api.example.invalid/")))
        controller.reportFailure(urlError(NSURLErrorSecureConnectionFailed, nil))
        // The same code in another domain.
        controller.reportFailure(NSError(
            domain: NSCocoaErrorDomain, code: NSURLErrorSecureConnectionFailed,
            userInfo: [NSURLErrorFailingURLErrorKey: declared]
        ))
        controller.reportFailure(CancellationError())

        XCTAssertTrue(core.reported.isEmpty, "\(core.reported)")
    }

    /// An application that pins certificates rejects the server by cancelling the challenge, and
    /// its task then ends as cancelled, like any task the application cancels. The helper cannot
    /// tell the two apart and reports neither; the application reports the host itself.
    func testARejectedServerIsTheApplicationsToReport() {
        controller.reportFailure(URLError(.cancelled, userInfo: [
            NSURLErrorFailingURLErrorKey: URL(string: "https://api.example.invalid/")!,
        ]))
        XCTAssertTrue(core.reported.isEmpty)

        controller.reportFailure(host: "api.example.invalid")
        XCTAssertEqual(core.reported, ["api.example.invalid"])
    }

    func testEveryHandshakeFailureCodeIsReported() {
        let codes = [
            NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
            NSURLErrorServerCertificateNotYetValid,
        ]
        for code in codes {
            controller.reportFailure(URLError(
                URLError.Code(rawValue: code),
                userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://A.cdn.example.invalid/x")!]
            ))
        }
        // The URL may come as a string only, and over a web socket.
        controller.reportFailure(NSError(
            domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
            userInfo: [NSURLErrorFailingURLStringErrorKey: "wss://api.example.invalid/socket"]
        ))

        XCTAssertEqual(core.reported, Array(repeating: "A.cdn.example.invalid", count: codes.count) + ["api.example.invalid"])
    }

    func testNothingIsReportedWhileTheSDKIsNotRouting() throws {
        let failure = NSError(
            domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
            userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://api.example.invalid/")!]
        )
        controller.stop()
        controller.reportFailure(failure)
        _ = try controller.start(OpenRungConfig(hosts: ["api.example.invalid"], mode: .off), platform: platform)
        controller.reportFailure(failure)

        XCTAssertTrue(core.reported.isEmpty)
    }

    /// A session delegate hears of every task's end through its metrics, whichever way the task
    /// was created, which makes it the one place to pass errors on from.
    func testASessionDelegateSeesEveryTasksError() async throws {
        final class Reporter: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
            let controller: Controller
            let ended = Collected<Int>()

            init(_ controller: Controller) { self.controller = controller }

            func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
                if let error = task.error { controller.reportFailure(error) }
                ended.add(task.taskIdentifier)
            }
        }
        proxy.answer = { _ in .notTLS }
        let reporter = Reporter(controller)
        let session = URLSession(
            configuration: URLSessionConfiguration.ephemeral.openRung(with: controller),
            delegate: reporter, delegateQueue: nil
        )

        // An async call, a completion handler, and a task that uses the delegate alone.
        _ = await session.outcome(of: "https://api.example.invalid/async")
        let done = expectation(description: "completion handler")
        session.dataTask(with: URL(string: "https://api.example.invalid/handler")!) { _, _, _ in done.fulfill() }.resume()
        await fulfillment(of: [done], timeout: 10)
        session.dataTask(with: URL(string: "https://a.cdn.example.invalid/delegate")!).resume()

        eventually("three tasks to end") { reporter.ended.values.count == 3 }
        XCTAssertEqual(core.reported, ["api.example.invalid", "api.example.invalid", "a.cdn.example.invalid"])
    }
}
