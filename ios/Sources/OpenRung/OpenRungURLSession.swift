// SPDX-License-Identifier: MPL-2.0

import Foundation
import Network

extension URLSessionConfiguration {
    /// Sends the connections of sessions made from this configuration to the declared hosts
    /// through the OpenRung SDK. Call it on the configuration the application's sessions are
    /// built from, after ``OpenRung/start(_:)`` and after the application's own proxy settings
    /// if it has any:
    ///
    /// ```swift
    /// let configuration = URLSessionConfiguration.default
    /// // ... the application's own configuration ...
    /// configuration.openRung()
    /// let session = URLSession(configuration: configuration)
    /// ```
    ///
    /// What it sets: `proxyConfigurations`, to ``OpenRung/proxyConfigurations``, replacing any
    /// set before. Nothing else: it changes no timeout, adds no retry, and leaves what is sent
    /// and received alone. A request that fails is the application's to retry; see the README
    /// for how long a first connection to a blocked host can take.
    ///
    /// While the SDK is not started, is started in ``OpenRungMode/off``, or cannot run in this
    /// process, it changes nothing at all, and sessions made from the configuration connect
    /// exactly as they would without the SDK.
    ///
    /// A session copies its configuration when it is created. A later ``OpenRung/start(_:)``
    /// with another mode or other hosts, or a ``OpenRung/stop()``, does not reach it: create a
    /// new session for that. Do not apply it to a background configuration, whose transfers
    /// continue outside the process, where the SDK's proxy does not exist.
    @discardableResult
    public func openRung() -> URLSessionConfiguration {
        openRung(with: OpenRung.controller)
    }

    func openRung(with controller: Controller) -> URLSessionConfiguration {
        let configurations = controller.proxyConfigurations()
        if !configurations.isEmpty {
            proxyConfigurations = configurations
        }
        return self
    }
}

extension OpenRung {
    /// The proxy configuration that sends connections to the declared hosts to the SDK's
    /// loopback proxy, with this process's credentials: what `URLSessionConfiguration.openRung()`
    /// sets. It is for whatever else takes proxy configurations, such as a web view's data
    /// store:
    ///
    /// ```swift
    /// webViewConfiguration.websiteDataStore.proxyConfigurations = OpenRung.proxyConfigurations
    /// ```
    ///
    /// Empty while the SDK is not started, is started in ``OpenRungMode/off``, or cannot run in
    /// this process.
    ///
    /// Only connections to the declared hosts go to the proxy; every other connection is left
    /// as it is without the SDK. The system matches whole name labels in both directions, so a
    /// name above or below a declared one (`example.org` and `a.api.example.org` for
    /// `api.example.org`) also goes to the proxy, which opens it direct: the SDK itself applies
    /// the exact rule. The system does not fall back to a direct connection when the proxy
    /// refuses one.
    public static var proxyConfigurations: [ProxyConfiguration] {
        controller.proxyConfigurations()
    }

    /// Reports the failure of a request to the SDK when it is one the SDK cannot see itself: a
    /// TLS handshake that failed for a declared host. TLS is end to end, so the SDK's proxy
    /// cannot tell a handshake that failed (a certificate that does not belong to the host,
    /// say) from one that succeeded.
    ///
    /// Call it with the error of every failed task of the sessions the helper was applied to,
    /// for example from the session delegate:
    ///
    /// ```swift
    /// func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    ///     if let error { OpenRung.reportFailure(error) }
    /// }
    /// ```
    ///
    /// Every other error is ignored: a timeout, a refused or lost connection and a failed name
    /// lookup are seen by the SDK's proxy itself, and an error for a host that is not declared
    /// is not the SDK's business.
    ///
    /// A cancelled task is ignored too, and that includes one the application cancelled itself
    /// by rejecting the server in `urlSession(_:didReceive:completionHandler:)`, as an
    /// application that pins certificates does: the task ends with `NSURLErrorCancelled`, which
    /// says nothing about why. Such an application calls ``reportFailure(host:)`` where it
    /// rejects the server. The host is the one the failing connection was for, which
    /// after a redirect is the redirect's target. Nothing is retried, and the error is not
    /// changed.
    public static func reportFailure(_ error: any Error) {
        controller.reportFailure(error)
    }
}

extension Controller {
    func proxyConfigurations() -> [ProxyConfiguration] {
        guard let routing = routing(),
              let port = NWEndpoint.Port(rawValue: UInt16(clamping: routing.proxy.port))
        else {
            return []
        }
        var configuration = ProxyConfiguration(
            httpCONNECTProxy: .hostPort(host: NWEndpoint.Host(routing.proxy.host), port: port)
        )
        configuration.applyCredential(username: routing.proxy.username, password: routing.proxy.password)
        configuration.matchDomains = routing.declared.matchDomains
        // A connection the proxy refuses must reach the application as a failure. With failover
        // the system would open it direct instead, which is a retry the SDK never makes and
        // which "always" must never fall back to.
        configuration.allowFailover = false
        return [configuration]
    }

    func reportFailure(_ error: any Error) {
        guard let host = FailedHandshake.host(of: error), declares(host) else {
            return
        }
        reportFailure(host: host)
    }
}

/// Which errors of a `URLSession` task are a TLS handshake failure, and for which host.
enum FailedHandshake {
    /// The secure connection could not be made, or the server's certificate was refused. These
    /// are raised while a connection is being opened, never on one that has carried a response.
    static let codes: Set<Int> = [
        NSURLErrorSecureConnectionFailed,
        NSURLErrorServerCertificateHasBadDate,
        NSURLErrorServerCertificateUntrusted,
        NSURLErrorServerCertificateHasUnknownRoot,
        NSURLErrorServerCertificateNotYetValid,
    ]

    /// The host of the connection whose handshake failed, or nil when `error` is anything else.
    static func host(of error: any Error) -> String? {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain, codes.contains(error.code) else {
            return nil
        }
        let failing = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            ?? (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
        guard let failing, let scheme = failing.scheme?.lowercased(), scheme == "https" || scheme == "wss" else {
            return nil
        }
        return failing.host
    }
}
