// SPDX-License-Identifier: MPL-2.0

import XCTest
@testable import OpenRung

final class NetworkObserverTests: XCTestCase {
    func testTheFingerprintIsThePreferredInterface() {
        let wifi = NetworkObserver.observation(satisfied: true, interfaces: [("en0", "wifi"), ("pdp_ip0", "cellular")])
        XCTAssertEqual(wifi, NetworkObservation(up: true, fingerprint: "en0|wifi"))

        // A second interface coming or going does not change where connections go.
        XCTAssertEqual(NetworkObserver.observation(satisfied: true, interfaces: [("en0", "wifi")]), wifi)

        let cellular = NetworkObserver.observation(satisfied: true, interfaces: [("pdp_ip0", "cellular")])
        XCTAssertNotEqual(cellular, wifi)
        // The user's VPN is a network of its own.
        XCTAssertNotEqual(NetworkObserver.observation(satisfied: true, interfaces: [("utun4", "other"), ("en0", "wifi")]), wifi)
    }

    func testNoUsablePathIsDown() {
        let down = NetworkObserver.observation(satisfied: false, interfaces: [("en0", "wifi")])
        XCTAssertEqual(down, NetworkObservation(up: false, fingerprint: ""))
        XCTAssertEqual(NetworkObserver.observation(satisfied: false, interfaces: []), down)
        XCTAssertEqual(
            NetworkObserver.observation(satisfied: true, interfaces: []),
            NetworkObservation(up: true, fingerprint: "unknown")
        )
    }

    func testTheCurrentNetworkIsDeliveredAndNothingAfterClose() {
        let seen = Collected<NetworkObservation>()
        let observer = NetworkObserver { seen.add($0) }
        eventually("the current network") { !seen.values.isEmpty }
        XCTAssertEqual(seen.values.count, 1, "one network, one observation")

        observer.close()
        let count = seen.values.count
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(seen.values.count, count)
    }

    func testDeliveryIsInOrder() {
        let seen = Collected<Int>()
        let delivery = Delivery<Int> { seen.add($0) }
        for value in 0..<100 { delivery.deliver(value) }
        XCTAssertEqual(seen.values, Array(0..<100))
    }

    func testNothingIsDeliveredOnceCloseHasReturned() {
        let seen = Collected<Int>()
        let delivery = Delivery<Int> { seen.add($0) }
        delivery.deliver(1)
        delivery.close()
        delivery.deliver(2)
        XCTAssertEqual(seen.values, [1])
    }

    /// A stop arrives while a delivery is under way on another thread: close waits for it to
    /// finish, and nothing follows.
    func testCloseWaitsForADeliveryUnderWay() {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = Collected<Int>()
        let delivery = Delivery<Int> { value in
            entered.signal()
            release.wait()
            finished.add(value)
        }
        DispatchQueue.global().async { delivery.deliver(1) }
        entered.wait()

        let closed = Collected<Bool>()
        DispatchQueue.global().async {
            delivery.close()
            closed.add(true)
        }
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(closed.values.isEmpty, "close returned while a delivery was under way")
        release.signal()
        eventually("close") { !closed.values.isEmpty }
        XCTAssertEqual(finished.values, [1])
        delivery.deliver(2)
        XCTAssertEqual(finished.values, [1])
    }

    func testAReceiverMayCloseItsOwnDelivery() {
        var delivery: Delivery<Int>!
        let seen = Collected<Int>()
        delivery = Delivery<Int> { value in
            seen.add(value)
            delivery.close()
        }
        delivery.deliver(1)
        delivery.deliver(2)
        XCTAssertEqual(seen.values, [1])
    }
}
