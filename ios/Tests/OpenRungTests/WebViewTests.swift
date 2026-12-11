// SPDX-License-Identifier: MPL-2.0

import WebKit
import XCTest
@testable import OpenRung

/// A web view does its own networking; its data store takes the same proxy configurations a
/// session does.
final class WebViewTests: XCTestCase {
    private final class Navigation: NSObject, WKNavigationDelegate {
        var finished: ((Result<Void, Error>) -> Void)?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished?(.success(()))
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finished?(.failure(error))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finished?(.failure(error))
        }
    }

    @MainActor
    private func load(_ url: String, in webView: WKWebView, _ navigation: Navigation) async -> Result<Void, Error> {
        await withCheckedContinuation { continuation in
            navigation.finished = { result in
                navigation.finished = nil
                continuation.resume(returning: result)
            }
            webView.load(URLRequest(url: URL(string: url)!))
        }
    }

    /// The first page a web view loads from the network in a process takes it seconds to begin,
    /// and on a slow machine minutes: it starts its helper processes first. That is the web
    /// view's own start-up, and has nothing to do with a proxy. It is the same with no proxy
    /// configuration at all, and in a test process, which has no application around it, it is
    /// far longer than in an application, where the first page through the SDK's proxy
    /// begins within half a second. While it lasts, a connection the web view has already
    /// opened through the proxy for the page simply waits.
    ///
    /// So the test pays for the start-up first, with a page that comes straight from a server
    /// on this machine, and says how long it took. What follows is then about the proxy alone.
    @MainActor
    func testAWebViewLoadsADeclaredHostThroughTheProxyAndOthersAroundIt() async throws {
        try LoopbackName.require()
        let proxy = try StandInProxy()
        proxy.answer = { _ in .serve("<html><body>through the proxy</body></html>") }
        let core = FakeCore(proxyPort: proxy.port)
        let controller = Controller(loadCore: { core })
        _ = try controller.start(OpenRungConfig(hosts: [LoopbackName.name]), platform: FakePlatform())
        let server = try LocalServer(body: "<html><body>around the proxy</body></html>")

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.websiteDataStore.proxyConfigurations = controller.proxyConfigurations()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: configuration)
        let navigation = Navigation()
        webView.navigationDelegate = navigation

        // The web view's start-up, on a destination the proxy configuration does not cover.
        let startUp = Date()
        let first = await load("http://127.0.0.1:\(server.port)/first", in: webView, navigation)
        if case .failure(let error) = first {
            XCTFail("the first page did not load: \(error)")
        }
        print(String(format: "WebViewTests: the web view's first page took %.1f s", Date().timeIntervalSince(startUp)))
        XCTAssertTrue(proxy.connects.isEmpty, "an undeclared destination reached the proxy")

        // The page exists only in the stand-in proxy, whatever listens on this machine's port 80.
        let throughProxy = Date()
        let declared = await load("http://\(LoopbackName.name)/page", in: webView, navigation)
        if case .failure(let error) = declared {
            XCTFail("the declared host did not load: \(error)")
        }
        print(String(format: "WebViewTests: the declared host's page took %.1f s", Date().timeIntervalSince(throughProxy)))
        // The web view may open more than one connection; each is for the declared host.
        XCTAssertEqual(Set(proxy.targets), ["\(LoopbackName.name):80"])
        XCTAssertEqual(proxy.requests.first, "GET /page HTTP/1.1")
        let text = try await webView.evaluateJavaScript("document.body.innerText") as? String
        XCTAssertEqual(text, "through the proxy")

        // An undeclared destination is still left to the web view, and not sent to the proxy.
        let other = await load("http://127.0.0.1:\(server.port)/other", in: webView, navigation)
        if case .failure(let error) = other {
            XCTFail("the undeclared destination did not load: \(error)")
        }
        XCTAssertEqual(server.requests, ["GET /first HTTP/1.1", "GET /other HTTP/1.1"])
        XCTAssertEqual(Set(proxy.targets), ["\(LoopbackName.name):80"], "an undeclared destination reached the proxy")
    }
}
