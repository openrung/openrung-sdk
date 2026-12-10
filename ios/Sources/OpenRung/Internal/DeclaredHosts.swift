// SPDX-License-Identifier: MPL-2.0

import Foundation

/// The declared hosts of a configuration the core has accepted, for the helper to tell which
/// connections to hand to the SDK's proxy.
///
/// The rule is the core's (`hostSet` in `sdkcore/hosts.go`) and must stay the same as it: a
/// pattern is an exact host name, or `*.suffix` for every name below the suffix and not the
/// suffix itself; names are compared without regard to case, surrounding space or a root dot.
/// The test uses the cases of the core's own test. Patterns are not validated here: the core
/// refuses a malformed one before this is built. Empty entries are dropped, as the binding
/// drops them before the core sees them.
struct DeclaredHosts: Sendable, Equatable {
    private let exact: Set<String>
    private let suffixes: [String] // each with its leading dot: ".example.org"

    init(_ patterns: [String]) {
        var exact = Set<String>()
        var suffixes = [String]()
        // The binding hands the core the patterns one a line and drops empty lines, so the core
        // sees an entry with a line end inside it as two patterns and never sees an empty one.
        // The same is done here. An empty name must not be kept in any case: given to the system
        // as a match domain it would send every host to the proxy.
        for raw in patterns.flatMap({ $0.components(separatedBy: "\n") }) {
            let pattern = Self.normalize(raw)
            if pattern.isEmpty {
                continue
            }
            if pattern.hasPrefix("*.") {
                suffixes.append(String(pattern.dropFirst()))
            } else {
                exact.insert(pattern)
            }
        }
        self.exact = exact
        self.suffixes = suffixes
    }

    func matches(_ host: String) -> Bool {
        let name = Self.normalize(host)
        return exact.contains(name) || suffixes.contains { name.count > $0.count && name.hasSuffix($0) }
    }

    /// The declared hosts as the system's proxy configuration takes them: plain domain names.
    /// An exact name stays as it is, and `*.suffix` becomes `suffix`.
    ///
    /// The system's rule is wider than the SDK's. It matches whole labels, and in both
    /// directions: a listed name, every name below it and every name above it. So some
    /// undeclared names reach the proxy too (the suffix of a wildcard, and the names above and
    /// below an exact one), and the core, which has the exact rule, opens those direct.
    var matchDomains: [String] {
        Set(exact).union(suffixes.map { String($0.dropFirst()) }).sorted()
    }

    private static func normalize(_ host: String) -> String {
        var name = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasSuffix(".") {
            name.removeLast()
        }
        return name
    }
}
