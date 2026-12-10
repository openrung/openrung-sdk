// SPDX-License-Identifier: MPL-2.0

import Foundation
import OpenRungCore

/// The SDK core as the wrapper uses it. The real one is the Go core; tests replace it.
protocol Core: AnyObject {
    var proxyHost: String { get }
    var proxyPort: Int { get }
    var proxyUsername: String { get }
    var proxyPassword: String { get }

    /// Throws when the core refuses the configuration.
    func start(
        hosts: [String],
        mode: String,
        brokerURL: String,
        stateDirectory: String,
        disableTelemetry: Bool,
        host: CoreHost
    ) throws

    func stop()

    func reportFailure(_ host: String)

    func updateNetworkState(up: Bool, fingerprint: String)
}

/// What the core calls back into, from threads of its own.
struct CoreHost {
    let publicKey: () throws -> Data
    let sign: (Data) throws -> Data
    let onState: (String) -> Void
    let onLog: (String) -> Void
}

/// The Go core, through its gomobile binding. Creating it binds the loopback proxy, and throws
/// when that fails.
final class GoCore: Core {
    private let sdk: BindingSDK

    init() throws {
        var failure: NSError?
        guard let sdk = BindingShared(&failure) else {
            throw failure ?? CocoaError(.featureUnsupported)
        }
        self.sdk = sdk
    }

    var proxyHost: String { sdk.proxyHost() }
    var proxyPort: Int { sdk.proxyPort() }
    var proxyUsername: String { sdk.proxyUsername() }
    var proxyPassword: String { sdk.proxyPassword() }

    func start(
        hosts: [String],
        mode: String,
        brokerURL: String,
        stateDirectory: String,
        disableTelemetry: Bool,
        host: CoreHost
    ) throws {
        let config = BindingConfig()
        // The binding takes the patterns one a line, as it does on Android. A pattern with a
        // line end inside it would reach the core as two, which the core then validates one by
        // one; the wrapper's own copy of the list (DeclaredHosts) would hold it as one name
        // that matches nothing.
        config.hosts = hosts.joined(separator: "\n")
        config.mode = mode
        config.brokerURL = brokerURL
        config.stateDir = stateDirectory
        config.disableTelemetry = disableTelemetry
        try sdk.start(config, host: HostAdapter(host))
    }

    func stop() { sdk.stop() }

    func reportFailure(_ host: String) { sdk.reportFailure(host) }

    func updateNetworkState(up: Bool, fingerprint: String) {
        sdk.updateNetworkState(up, fingerprint: fingerprint)
    }

    /// The version of the Go core this package was built with.
    static var version: String { BindingCoreVersion() }
}

/// The Go binding's host interface, as an Objective-C object the Go side can hold.
private final class HostAdapter: NSObject, BindingHostProtocol {
    private let host: CoreHost

    init(_ host: CoreHost) {
        self.host = host
    }

    func publicKey() throws -> Data { try host.publicKey() }

    func sign(_ digest: Data?) throws -> Data { try host.sign(digest ?? Data()) }

    func onState(_ state: String?) {
        if let state { host.onState(state) }
    }

    func onLog(_ line: String?) {
        if let line { host.onLog(line) }
    }
}
