// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import java.util.Locale

/**
 * The declared hosts of a configuration the core has accepted, for the helpers to tell which
 * connections to hand to the SDK's proxy.
 *
 * The rule is the core's (`hostSet` in `sdkcore/hosts.go`) and must stay the same as it: a
 * pattern is an exact host name, or `*.suffix` for every name below the suffix and not the
 * suffix itself; names are compared without regard to case, surrounding space or a root dot.
 * The test uses the cases of the core's own test. Patterns are not validated here: the core
 * refuses a malformed one before this is built.
 */
internal class DeclaredHosts(patterns: List<String>) {
    private val exact = HashSet<String>()
    private val suffixes = ArrayList<String>() // each with its leading dot: ".example.org"

    init {
        for (raw in patterns) {
            val pattern = normalize(raw)
            if (pattern.startsWith("*.")) suffixes += pattern.substring(1) else exact += pattern
        }
    }

    fun matches(host: String): Boolean {
        val name = normalize(host)
        return name in exact || suffixes.any { name.length > it.length && name.endsWith(it) }
    }

    private fun normalize(host: String): String = host.trim().lowercase(Locale.ROOT).removeSuffix(".")
}
