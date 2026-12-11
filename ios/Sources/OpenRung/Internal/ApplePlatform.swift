// SPDX-License-Identifier: MPL-2.0

import Foundation
import os

final class ApplePlatform: Platform {
    static let shared = ApplePlatform()

    private let key = InstallationKey.keychain()
    private let log = Logger(subsystem: "org.openrung.sdk", category: "OpenRung")

    // In Application Support, and never backed up or moved to another device: the state belongs
    // to this installation's key, which never leaves this device's keychain. The telemetry
    // client identifier is kept here too, so it is this installation's and is gone with the
    // application's data.
    func stateDirectory() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        var directory = base.appendingPathComponent("openrung-sdk", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        } catch {
            warn("cannot prepare the SDK's state directory", error)
        }
        return directory.path
    }

    func installationKey() -> InstallationKey { key }

    func watchNetwork(_ deliver: @escaping (NetworkObservation) -> Void) -> NetworkWatch {
        NetworkObserver(deliver: deliver)
    }

    func warn(_ message: String, _ cause: (any Error)?) {
        if let cause {
            log.warning("\(message, privacy: .public): \(cause.localizedDescription, privacy: .public)")
        } else {
            log.warning("\(message, privacy: .public)")
        }
    }
}
