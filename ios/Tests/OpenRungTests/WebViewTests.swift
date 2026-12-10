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

    /// The declared host has a name that resolves. With a name that does not exist, the web
    /// view was seen to open the connection through the proxy at once and then hold it, for
    /// seconds on one machine and for minutes on another, before sending its request or opening
    /// a second connection. Why it waits was not established; a name that resolves keeps the
    /// test from depending on it.
    @MainActor
    func testAWebViewLoadsADeclaredHostThroughTheProxyAndOthersAroundIt() async throws {
        try LoopbackName.require()
        let proxy = try StandInProxy()
        proxy.answer = { _ in .serve("<html><body>through the proxy</body></html>") }
        let core = FakeCore(proxyPort: proxy.port)
        let controller = Controller(loadCore: { core })
        _ = try controller.start(OpenRungConfig(hosts: [LoopbackName.name]), platform: FakePlatform())

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.websiteDataStore.proxyConfigurations = controller.proxyConfigurations()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: configuration)
        let navigation = Navigation()
        webView.navigationDelegate = navigation

        // The page exists only in the stand-in proxy, whatever listens on this machine's port 80.
        let declared = await load("http://\(LoopbackName.name)/page", in: webView, navigation)
        if case .failure(let error) = declared {
            XCTFail("the declared host did not load: \(error)")
        }
        // The web view may open more than one connection; each is for the declared host.
        XCTAssertEqual(Set(proxy.targets), ["\(LoopbackName.name):80"])
        XCTAssertEqual(proxy.requests.first, "GET /page HTTP/1.1")
        let text = try await webView.evaluateJavaScript("document.body.innerText") as? String
        XCTAssertEqual(text, "through the proxy")

        // An undeclared destination is left to the web view: it loads, and not through the proxy.
        let server = try LocalServer(body: "<html><body>around the proxy</body></html>")
        let other = await load("http://127.0.0.1:\(server.port)/other", in: webView, navigation)
        if case .failure(let error) = other {
            XCTFail("the undeclared destination did not load: \(error)")
        }
        XCTAssertEqual(server.requests.first, "GET /other HTTP/1.1")
        XCTAssertEqual(Set(proxy.targets), ["\(LoopbackName.name):80"], "an undeclared destination reached the proxy")
    }
}
