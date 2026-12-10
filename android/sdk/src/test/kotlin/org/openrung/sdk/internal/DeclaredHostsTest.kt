// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class DeclaredHostsTest {
    /**
     * The patterns and the cases of `TestHostPatterns` in `sdkcore/proxy_test.go`. Keep the two
     * the same: a host the helper and the core disagree about is either sent to the proxy for
     * nothing or never relayed.
     */
    @Test
    fun matchesWhatTheCoreMatches() {
        val hosts = DeclaredHosts(listOf("API.Example.org.", "*.cdn.example.org", "  plain.example  "))
        val cases = mapOf(
            "api.example.org" to true,
            "API.EXAMPLE.ORG" to true,
            "api.example.org." to true,
            "plain.example" to true,
            "a.cdn.example.org" to true,
            "a.b.cdn.example.org" to true,
            "cdn.example.org" to false, // the suffix itself is not included
            "xcdn.example.org" to false,
            "example.org" to false,
            "api.example.org.evil.io" to false,
            "evil-api.example.org" to false,
            "192.0.2.1" to false,
            "" to false,
        )
        for ((host, want) in cases) assertEquals("matches(\"$host\")", want, hosts.matches(host))
    }

    @Test
    fun aWildcardIsCaseInsensitiveToo() {
        val hosts = DeclaredHosts(listOf("*.CDN.Example.org"))
        assertEquals(true, hosts.matches("A.cdn.EXAMPLE.org."))
        assertFalse(hosts.matches("CDN.example.org"))
    }

    @Test
    fun noPatternsMatchNothing() {
        assertFalse(DeclaredHosts(emptyList()).matches("api.example.org"))
    }
}
