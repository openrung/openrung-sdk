// SPDX-License-Identifier: MPL-2.0

import XCTest
@testable import OpenRung

final class DeclaredHostsTests: XCTestCase {
    /// The patterns and the cases of `TestHostPatterns` in `sdkcore/proxy_test.go`. Keep the two
    /// the same: a host the helper and the core disagree about is either reported for nothing
    /// or never reported.
    func testMatchesWhatTheCoreMatches() {
        let hosts = DeclaredHosts(["API.Example.org.", "*.cdn.example.org", "  plain.example  "])
        let cases: [(String, Bool)] = [
            ("api.example.org", true),
            ("API.EXAMPLE.ORG", true),
            ("api.example.org.", true),
            ("plain.example", true),
            ("a.cdn.example.org", true),
            ("a.b.cdn.example.org", true),
            ("cdn.example.org", false), // the suffix itself is not included
            ("xcdn.example.org", false),
            ("example.org", false),
            ("api.example.org.evil.io", false),
            ("evil-api.example.org", false),
            ("192.0.2.1", false),
            ("", false),
        ]
        for (host, want) in cases {
            XCTAssertEqual(hosts.matches(host), want, "matches(\"\(host)\")")
        }
    }

    func testAWildcardIsCaseInsensitiveToo() {
        let hosts = DeclaredHosts(["*.CDN.Example.org"])
        XCTAssertTrue(hosts.matches("A.cdn.EXAMPLE.org."))
        XCTAssertFalse(hosts.matches("CDN.example.org"))
    }

    /// The core trims every kind of space around a name, line ends included.
    func testSpaceAndLineEndsAroundANameAreIgnored() {
        let hosts = DeclaredHosts(["\tapi.example.org\n", "\r\n *.cdn.example.org \u{00a0}"])
        XCTAssertTrue(hosts.matches("api.example.org"))
        XCTAssertTrue(hosts.matches("\n api.example.org.\r\n"))
        XCTAssertTrue(hosts.matches("a.cdn.example.org\n"))
        XCTAssertEqual(hosts.matchDomains, ["api.example.org", "cdn.example.org"])
    }

    /// The binding hands the core one pattern a line and drops empty lines, so an empty entry
    /// declares nothing. It must declare nothing here either: an empty name given to the
    /// system would match every host.
    func testEmptyEntriesDeclareNothing() {
        let hosts = DeclaredHosts(["api.example.org", "", "   ", "\n", "*.cdn.example.org"])
        XCTAssertEqual(hosts.matchDomains, ["api.example.org", "cdn.example.org"])
        XCTAssertFalse(hosts.matches(""))
        XCTAssertFalse(hosts.matches(" "))
        XCTAssertFalse(hosts.matches("other.example.org"))
        XCTAssertEqual(DeclaredHosts(["", " "]).matchDomains, [])
    }

    /// An entry with a line end inside it reaches the core as two patterns.
    func testAnEntryWithALineEndIsTwoPatterns() {
        let hosts = DeclaredHosts(["api.example.org\r\n*.cdn.example.org\n"])
        XCTAssertTrue(hosts.matches("api.example.org"))
        XCTAssertTrue(hosts.matches("a.cdn.example.org"))
        XCTAssertEqual(hosts.matchDomains, ["api.example.org", "cdn.example.org"])
    }

    func testNoPatternsMatchNothing() {
        XCTAssertFalse(DeclaredHosts([]).matches("api.example.org"))
        XCTAssertEqual(DeclaredHosts([]).matchDomains, [])
    }

    /// What the system's proxy configuration is given: plain names, a wildcard as its suffix,
    /// each once.
    func testMatchDomainsArePlainNames() {
        let hosts = DeclaredHosts(["API.Example.org.", "*.cdn.example.org", "cdn.example.org", "*.Example.ORG"])
        XCTAssertEqual(hosts.matchDomains, ["api.example.org", "cdn.example.org", "example.org"])
    }
}
