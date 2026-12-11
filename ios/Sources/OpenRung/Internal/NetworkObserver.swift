// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import Network

/// Hands values to a receiver one at a time and in order, and stops for good when it is closed:
/// once `close()` has returned, the receiver is not called again. A value that arrives later is
/// dropped, and a call that was under way has finished.
final class Delivery<Value>: @unchecked Sendable {
    private let receiver: (Value) -> Void
    // Recursive, so a receiver that closes its own delivery does not wait for itself.
    private let delivering = NSRecursiveLock()
    private var closed = false

    init(_ receiver: @escaping (Value) -> Void) {
        self.receiver = receiver
    }

    func deliver(_ value: Value) {
        delivering.lock()
        defer { delivering.unlock() }
        if !closed {
            receiver(value)
        }
    }

    func close() {
        // Waits out a call that is under way. Any later one sees the mark.
        delivering.lock()
        closed = true
        delivering.unlock()
    }
}

/// Watches the network the application's own connections use (the system's preferred path,
/// which is the user's VPN when one is on) and reports each change of it.
///
/// The current network is delivered as soon as the system reports it, shortly after this is
/// created, and every change after it, one at a time and in order, on a queue of this
/// observer's. Nothing is delivered once `close()` has returned, so an observer that replaces
/// this one is never overtaken by it.
final class NetworkObserver: NetworkWatch {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "org.openrung.sdk.network")
    private let delivery: Delivery<NetworkObservation>
    private var last: NetworkObservation? // only touched on the queue

    init(deliver: @escaping (NetworkObservation) -> Void) {
        delivery = Delivery(deliver)
        monitor.pathUpdateHandler = { [weak self] path in
            self?.publish(Self.observation(of: path))
        }
        monitor.start(queue: queue)
    }

    private func publish(_ observation: NetworkObservation) {
        guard observation != last else { return }
        last = observation
        delivery.deliver(observation)
    }

    func close() {
        monitor.cancel()
        delivery.close()
    }

    deinit {
        monitor.cancel()
    }

    static func observation(of path: NWPath) -> NetworkObservation {
        observation(
            satisfied: path.status == .satisfied,
            interfaces: path.availableInterfaces.map { (name: $0.name, type: typeName($0.type)) },
            gateways: path.gateways.map { String(describing: $0) }
        )
    }

    /// What tells one network from another, and nothing that changes while the device stays on
    /// the same one: a change clears what the SDK has learned about the direct path, so a
    /// fingerprint that flickered would cost a slow first request each time.
    ///
    /// It is the interface the system prefers, the first of the path's, by name and kind, and
    /// the path's gateways. The interface alone would make every Wi-Fi network the same one:
    /// the routers tell two of them apart when the device moves from one to the other without
    /// the path ever being reported down. (Two networks whose routers have the same addresses
    /// are still one; an IPv6 router's link-local address is usually its own.) The gateways go
    /// in as a digest, so no address is part of anything the SDK holds or logs.
    ///
    /// Left out: the other interfaces, since a second one coming and going (the cellular one
    /// behind Wi-Fi, say) does not change where connections go; the device's own addresses;
    /// and the path's flags.
    static func observation(
        satisfied: Bool, interfaces: [(name: String, type: String)], gateways: [String] = []
    ) -> NetworkObservation {
        guard satisfied else {
            return NetworkObservation(up: false, fingerprint: "")
        }
        guard let preferred = interfaces.first else {
            return NetworkObservation(up: true, fingerprint: "unknown")
        }
        var routers = ""
        if !gateways.isEmpty {
            let digest = SHA256.hash(data: Data(gateways.sorted().joined(separator: "\n").utf8))
            routers = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        }
        return NetworkObservation(up: true, fingerprint: "\(preferred.name)|\(preferred.type)|\(routers)")
    }

    private static func typeName(_ type: NWInterface.InterfaceType) -> String {
        switch type {
        case .wifi: return "wifi"
        case .cellular: return "cellular"
        case .wiredEthernet: return "ethernet"
        case .loopback: return "loopback"
        case .other: return "other"
        @unknown default: return "unknown"
        }
    }
}
