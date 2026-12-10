// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Every way an application can already write a configuration keeps compiling and keeps meaning
 * what it meant. Most of this test is that it compiles.
 */
class OpenRungConfigTest {
    private val hosts = listOf("api.example.org")
    private val lines = mutableListOf<String>()

    private fun assertLogs(config: OpenRungConfig) {
        lines.clear()
        assertNotNull(config.logger)
        config.logger!!("line")
        assertEquals(listOf("line"), lines)
        assertTrue("telemetry stays on", config.telemetry)
    }

    @Test
    fun theLoggerCanBeATrailingLambda() {
        assertLogs(OpenRungConfig(hosts) { lines += it })
        assertLogs(OpenRungConfig(hosts, OpenRungMode.ALWAYS) { lines += it })
        assertLogs(OpenRungConfig(hosts, OpenRungMode.ALWAYS, "https://broker.example") { lines += it })
        assertLogs(OpenRungConfig(hosts, brokerUrl = "https://broker.example") { lines += it })
    }

    @Test
    fun theLoggerCanBeTheFourthArgument() {
        val logger: (String) -> Unit = { lines += it }
        val config = OpenRungConfig(hosts, OpenRungMode.ALWAYS, "https://broker.example", logger)
        assertLogs(config)
        assertSame(logger, config.logger)
        assertEquals(OpenRungMode.ALWAYS, config.mode)
        assertEquals("https://broker.example", config.brokerUrl)
        assertNull(OpenRungConfig(hosts, OpenRungMode.AUTO, null, null).logger)
    }

    @Test
    fun theDefaultsAreWhatTheyWere() {
        val config = OpenRungConfig(hosts)
        assertEquals(hosts, config.hosts)
        assertEquals(OpenRungMode.AUTO, config.mode)
        assertNull(config.brokerUrl)
        assertNull(config.logger)
        assertTrue(config.telemetry)
        assertLogs(OpenRungConfig(hosts = hosts, logger = { lines += it }))
    }

    @Test
    fun telemetryCanBeTurnedOffInEveryShape() {
        assertEquals(false, OpenRungConfig(hosts, telemetry = false).telemetry)
        assertEquals(false, OpenRungConfig(hosts, OpenRungMode.ALWAYS, null, false).telemetry)
        val withLogger = OpenRungConfig(hosts, telemetry = false) { lines += it }
        assertEquals(false, withLogger.telemetry)
        assertNotNull(withLogger.logger)
    }
}
