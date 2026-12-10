// SPDX-License-Identifier: MPL-2.0

import Foundation

/// One observation of the device's network. The fingerprint only has to differ between networks.
struct NetworkObservation: Equatable, Sendable {
    let up: Bool
    let fingerprint: String
}

/// A running watch of the network. Once `close()` has returned, nothing more is delivered.
protocol NetworkWatch: AnyObject {
    func close()
}

/// What the controller needs from the device. The real one is `ApplePlatform`.
protocol Platform {
    /// A private directory for what the core keeps between runs.
    func stateDirectory() -> String

    func installationKey() -> InstallationKey

    /// Calls `deliver` with the current network as soon as it is known, and again on every
    /// change, one call at a time and in order, until the result is closed.
    func watchNetwork(_ deliver: @escaping (NetworkObservation) -> Void) -> NetworkWatch

    func warn(_ message: String, _ cause: (any Error)?)
}

/// The SDK's lifecycle, kept apart from the system so it can be tested: the core is set up once,
/// on first need, and a core that cannot be set up leaves the application exactly as it was.
final class Controller: @unchecked Sendable {
    /// What the helper needs while connections should go through the SDK.
    struct Routing {
        let proxy: OpenRungProxy
        let declared: DeclaredHosts
    }

    private let loadCore: () throws -> Core

    // Held for the whole of start and stop, and while the core is being set up.
    private let lifecycle = NSLock()
    private var loaded = false
    private var loadFailure: (any Error)?
    private var network: NetworkWatch?

    // Guards what is read from any thread, including the core's own. Never held across a call
    // into the core or the application.
    private let fields = NSLock()
    private var core: Core?
    private var endpoint: OpenRungProxy?
    // The declared hosts while the SDK is started in a mode that can use a relay, and nil
    // otherwise.
    private var declared: DeclaredHosts?
    private var current = OpenRungState.idle
    private var listeners: [UUID: AsyncStream<OpenRungState>.Continuation] = [:]

    // The application's logger gets its own queue. The core reports a log line from inside
    // whatever call produced it, on that call's thread, and some of those calls are made while
    // this class holds its lifecycle lock. A logger run there could block the core, and one
    // that called back into the SDK could wait for that lock for ever.
    private let logs = DispatchQueue(label: "org.openrung.sdk.log")

    init(loadCore: @escaping () throws -> Core) {
        self.loadCore = loadCore
    }

    var state: OpenRungState {
        fields.withLock { current }
    }

    /// The current state and then every later one, in order.
    func states() -> AsyncStream<OpenRungState> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let id = UUID()
            fields.withLock {
                // Under the lock, so no change can slip in before the current state.
                continuation.yield(current)
                listeners[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.fields.withLock { self.listeners[id] = nil }
            }
        }
    }

    private func publish(_ wire: String) {
        // The core reports every change in order, across restarts too, so the last value set
        // here is always the current one.
        guard let state = OpenRungState(rawValue: wire) else { return }
        fields.withLock {
            guard state != current else { return }
            current = state
            for listener in listeners.values {
                listener.yield(state)
            }
        }
    }

    /// The core, or nil when it cannot run here. It is set up once; a failure is final. Call
    /// with the lifecycle lock held.
    private func loadedCore() -> Core? {
        if !loaded {
            loaded = true
            do {
                let core = try loadCore()
                let endpoint = OpenRungProxy(
                    host: core.proxyHost,
                    port: core.proxyPort,
                    username: core.proxyUsername,
                    password: core.proxyPassword
                )
                fields.withLock {
                    self.core = core
                    self.endpoint = endpoint
                }
            } catch {
                loadFailure = error
            }
        }
        return fields.withLock { core }
    }

    /// The loopback proxy, setting the core up if this is the first need of it.
    func proxy() -> OpenRungProxy? {
        if let endpoint = fields.withLock({ endpoint }) {
            return endpoint
        }
        lifecycle.withLock { _ = loadedCore() }
        return fields.withLock { endpoint }
    }

    /// The loopback proxy and the declared hosts while the SDK is started in a mode that can
    /// use a relay, and nil otherwise: stopped, never started, started in "off", or unable to
    /// run here. In those states nothing could ever be relayed, so the helper leaves the
    /// application's sessions exactly as they would be without the SDK. Never sets the core up
    /// and never blocks.
    func routing() -> Routing? {
        fields.withLock {
            guard let declared, let endpoint else { return nil }
            return Routing(proxy: endpoint, declared: declared)
        }
    }

    /// Whether `host` is one of the declared hosts of a started SDK that can use a relay.
    func declares(_ host: String) -> Bool {
        fields.withLock { declared }?.matches(host) ?? false
    }

    func start(_ config: OpenRungConfig, platform: Platform) throws -> Bool {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        guard let core = loadedCore() else {
            platform.warn("the OpenRung core is unavailable in this process; connections go direct", loadFailure)
            return false
        }
        let key = platform.installationKey()
        let logger = config.logger
        let logs = logs
        let host = CoreHost(
            publicKey: key.publicKey,
            sign: key.sign,
            onState: { [weak self] state in self?.publish(state) },
            onLog: { line in
                guard let logger else { return }
                logs.async { logger(line) }
            }
        )
        do {
            try core.start(
                hosts: config.hosts,
                mode: config.mode.rawValue,
                brokerURL: config.brokerURL ?? "",
                stateDirectory: platform.stateDirectory(),
                disableTelemetry: !config.telemetry,
                host: host
            )
        } catch {
            // The core refuses only a configuration, and keeps the one it had.
            throw OpenRungConfigurationError(reason: error.localizedDescription)
        }
        // The first observation after a start is the core's baseline, and only a later one that
        // differs counts as a change of network. The old watch is closed first, so nothing it
        // had in hand can arrive after the new one's baseline.
        network?.close()
        network = platform.watchNetwork { core.updateNetworkState(up: $0.up, fingerprint: $0.fingerprint) }
        let declared = config.mode != .off ? DeclaredHosts(config.hosts) : nil
        fields.withLock { self.declared = declared }
        return true
    }

    func stop() {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        fields.withLock { declared = nil }
        network?.close()
        network = nil
        fields.withLock { core }?.stop()
    }

    func reportFailure(host: String) {
        // A core that was never set up has no configuration, so there is nothing to tell it.
        fields.withLock { core }?.reportFailure(host)
    }
}
