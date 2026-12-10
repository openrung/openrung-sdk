// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import XCTest
@testable import OpenRung

/// A core that records what the wrapper asks of it.
final class FakeCore: Core, @unchecked Sendable {
    struct Start: Equatable {
        let hosts: [String]
        let mode: String
        let brokerURL: String
        let stateDirectory: String
        let disableTelemetry: Bool
    }

    let proxyHost: String
    let proxyPort: Int
    let proxyUsername = "user"
    let proxyPassword = "secret"

    private let lock = NSLock()
    private var _starts: [Start] = []
    private var _events: [String] = []
    private var _reported: [String] = []
    private var _host: CoreHost?
    var refuse: String?
    /// A line the core logs from inside `start`, as the real one does.
    var logDuringStart: String?

    init(proxyHost: String = "127.0.0.1", proxyPort: Int = 4321) {
        self.proxyHost = proxyHost
        self.proxyPort = proxyPort
    }

    var starts: [Start] { lock.withLock { _starts } }
    /// Starts, stops and network observations, in the order the core saw them.
    var events: [String] { lock.withLock { _events } }
    var reported: [String] { lock.withLock { _reported } }
    var host: CoreHost? { lock.withLock { _host } }

    func start(
        hosts: [String], mode: String, brokerURL: String, stateDirectory: String,
        disableTelemetry: Bool, host: CoreHost
    ) throws {
        if let refuse {
            throw NSError(domain: "go", code: 1, userInfo: [NSLocalizedDescriptionKey: refuse])
        }
        lock.withLock {
            _starts.append(Start(
                hosts: hosts, mode: mode, brokerURL: brokerURL, stateDirectory: stateDirectory,
                disableTelemetry: disableTelemetry
            ))
            _events.append("start \(mode)")
            _host = host
        }
        if let logDuringStart {
            host.onLog(logDuringStart)
        }
        host.onState("direct")
    }

    func stop() {
        let host = lock.withLock {
            _events.append("stop")
            return _host
        }
        host?.onState("idle")
    }

    func reportFailure(_ host: String) {
        lock.withLock { _reported.append(host) }
    }

    func updateNetworkState(up: Bool, fingerprint: String) {
        lock.withLock { _events.append("network \(up ? "up" : "down") \(fingerprint)") }
    }
}

/// A network watch the test drives by hand.
final class FakeWatch: NetworkWatch, @unchecked Sendable {
    private let delivery: Delivery<NetworkObservation>
    private let lock = NSLock()
    private var _closed = false

    init(_ deliver: @escaping (NetworkObservation) -> Void) {
        delivery = Delivery(deliver)
    }

    var closed: Bool { lock.withLock { _closed } }

    func send(up: Bool = true, _ fingerprint: String) {
        delivery.deliver(NetworkObservation(up: up, fingerprint: fingerprint))
    }

    func close() {
        lock.withLock { _closed = true }
        delivery.close()
    }
}

final class FakePlatform: Platform, @unchecked Sendable {
    private let lock = NSLock()
    private var _watches: [FakeWatch] = []
    private var _warnings: [String] = []
    /// What every new watch delivers at once, as the real one delivers the current network.
    var baseline: String? = "wifi"
    let key: InstallationKey

    init(key: InstallationKey = InstallationKey(source: { throw CocoaError(.featureUnsupported) })) {
        self.key = key
    }

    var watches: [FakeWatch] { lock.withLock { _watches } }
    var warnings: [String] { lock.withLock { _warnings } }

    func stateDirectory() -> String { "/state" }

    func installationKey() -> InstallationKey { key }

    func watchNetwork(_ deliver: @escaping (NetworkObservation) -> Void) -> NetworkWatch {
        let watch = FakeWatch(deliver)
        lock.withLock { _watches.append(watch) }
        if let baseline {
            watch.send(baseline)
        }
        return watch
    }

    func warn(_ message: String, _ cause: (any Error)?) {
        lock.withLock { _warnings.append(message) }
    }
}

/// A box for values a test collects from other threads.
final class Collected<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Value] = []

    var values: [Value] { lock.withLock { _values } }

    func add(_ value: Value) {
        lock.withLock { _values.append(value) }
    }
}

extension XCTestCase {
    /// Waits until `condition` holds, failing the test when it does not within `timeout`.
    func eventually(
        _ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }
}
