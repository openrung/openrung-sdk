// SPDX-License-Identifier: MPL-2.0

import Foundation

/// How connections to the declared hosts are routed. Every other host goes direct in every mode.
public enum OpenRungMode: String, Sendable, CaseIterable {
    /// A declared host is tried direct first and goes through a relay once the direct path has
    /// failed.
    case auto

    /// Every connection to a declared host goes through a relay. It waits for one and fails when
    /// none can be reached; it never falls back to the direct path. The relay connection is
    /// established when the SDK is started, not when it is first needed. The one exception is a
    /// connection to port 80: plain HTTP is something a relay could read, so it always goes
    /// direct.
    case always

    /// Everything goes direct, and neither a broker nor a relay is ever contacted. The helper
    /// leaves a session's configuration as it is without the SDK.
    case off
}

/// The SDK's condition, for an application to show.
public enum OpenRungState: String, Sendable, CaseIterable {
    /// Not started. The helper leaves a session's configuration as it is without the SDK.
    case idle

    /// Started, and no relay connection is open or wanted.
    case direct

    /// A relay connection is being established.
    case connecting

    /// A relay connection is up; the declared hosts that need it are carried through it.
    case relayed

    /// No relay could be reached. Direct traffic is unaffected; a declared host that needs a
    /// relay fails until a later attempt succeeds.
    case failed
}

/// What ``OpenRung/start(_:)`` needs.
public struct OpenRungConfig: Sendable {
    /// The application's own backends: exact host names, or `*.suffix` for every name below a
    /// suffix (the suffix itself is a separate entry). Only these are ever carried through a
    /// relay. Addresses, ports, URLs and patterns for a whole top-level domain are refused.
    public var hosts: [String]

    /// See ``OpenRungMode``.
    public var mode: OpenRungMode

    /// A broker to use in place of the built-in ones, for testing against a deployment of your
    /// own. Leave it nil otherwise.
    public var brokerURL: String?

    /// Whether the SDK reports the outcome of its relay connections to the broker. It is on by
    /// default. With false nothing is recorded, kept or sent, the public-address lookup that
    /// labels the reports is not made, no client identifier is created, and requests to the
    /// broker carry no client or session identifier. Relaying works the same either way. The
    /// README lists what the reports carry.
    public var telemetry: Bool

    /// Receives the connection engine's log lines, and one line for each connection that a relay
    /// carries, in order, on a queue of the SDK's that is used for nothing else, so it may take
    /// its time and may call back into ``OpenRung``. The lines name relays and broker endpoints,
    /// never the destinations of the application's traffic. Nil discards them, which is what a
    /// release build wants.
    public var logger: (@Sendable (String) -> Void)?

    public init(
        hosts: [String],
        mode: OpenRungMode = .auto,
        brokerURL: String? = nil,
        telemetry: Bool = true,
        logger: (@Sendable (String) -> Void)? = nil
    ) {
        self.hosts = hosts
        self.mode = mode
        self.brokerURL = brokerURL
        self.telemetry = telemetry
        self.logger = logger
    }
}

/// The SDK's loopback proxy, for an HTTP stack the helper does not cover. The one port speaks
/// HTTP `CONNECT` and SOCKS5, and both require the credentials, which are generated for this
/// process and are worthless outside it.
///
/// Hand the proxy host names, not addresses the application resolved itself: a declared host is
/// recognised by its name.
public struct OpenRungProxy: Sendable, Equatable {
    public let host: String
    public let port: Int
    public let username: String
    public let password: String
}

/// Thrown by ``OpenRung/start(_:)`` for a configuration the SDK refuses.
public struct OpenRungConfigurationError: LocalizedError, Sendable {
    /// What was wrong with the configuration.
    public let reason: String

    public var errorDescription: String? { reason }
}

/// The OpenRung SDK. One per process; every member is safe to call from any thread.
///
/// The SDK keeps the application's own backends reachable when the direct path to them is
/// refused. It is in-app and proxy-only: point the application's sessions at it (with
/// `URLSessionConfiguration.openRung()`) and declare the backends in ``OpenRungConfig/hosts``.
public enum OpenRung {
    static let controller = Controller(loadCore: { try GoCore() })

    /// The current state. It starts as ``OpenRungState/idle``.
    public static var state: OpenRungState { controller.state }

    /// The current state, and then every later one, in order. Each access is a new stream.
    public static var states: AsyncStream<OpenRungState> { controller.states() }

    /// The loopback proxy, or nil when the SDK cannot run in this process. It is available
    /// before ``start(_:)`` and after ``stop()``, and carries direct traffic then.
    public static var proxy: OpenRungProxy? { controller.proxy() }

    /// Starts the SDK, or replaces the configuration of a started one.
    ///
    /// The first call in a process binds the loopback proxy and reads the installation's key
    /// from the Keychain when a relay is first wanted.
    ///
    /// What starting sets off depends on the mode. In ``OpenRungMode/auto`` it contacts nothing:
    /// that waits until a declared host needs a relay. In ``OpenRungMode/always`` the relay
    /// connection is established at once, so a broker, a relay and, unless
    /// ``OpenRungConfig/telemetry`` is false, a public-address lookup service are contacted from
    /// this call on. In ``OpenRungMode/off`` nothing ever is. The README lists what is
    /// contacted, and what the engine's telemetry carries.
    ///
    /// A session keeps the proxy configuration it was created with, so start the SDK before
    /// creating the sessions that should use it.
    ///
    /// - Returns: false when the SDK cannot run in this process (its loopback proxy could not be
    ///   set up). The application's networking is unaffected: the helper then leaves every
    ///   session as it is without the SDK.
    /// - Throws: ``OpenRungConfigurationError`` for a configuration the SDK refuses, such as no
    ///   declared hosts or a malformed host pattern. A started SDK then keeps its earlier
    ///   configuration.
    @discardableResult
    public static func start(_ config: OpenRungConfig) throws -> Bool {
        try controller.start(config, platform: ApplePlatform.shared)
    }

    /// Ends the relay connection and forgets the configuration. Connections that were going
    /// through a relay are closed; everything else carries on, direct.
    ///
    /// A session created while the SDK was started still sends its declared hosts to the
    /// loopback proxy, which then opens them direct. Create new sessions to take the SDK out of
    /// their path altogether.
    public static func stop() {
        controller.stop()
    }

    /// Reports that a connection to `host` failed in a way the SDK cannot see, because TLS is
    /// end to end between the application and its backend: a certificate that does not belong
    /// to the host, for example. In ``OpenRungMode/auto`` a declared host is then treated like
    /// one whose direct connection failed, and later connections to it use a relay until the
    /// network changes. Nothing is retried.
    ///
    /// ``reportFailure(_:)`` does this for the error of a failed `URLSession` task. Call this one
    /// for failures of another HTTP stack, or for a signal only the application has.
    public static func reportFailure(host: String) {
        controller.reportFailure(host: host)
    }
}
