// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import java.security.KeyPairGenerator
import java.security.spec.ECGenParameterSpec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.openrung.sdk.OpenRungConfig
import org.openrung.sdk.OpenRungMode
import org.openrung.sdk.OpenRungState

class ControllerTest {
    /** Records every call in order, so a test can assert on the sequence. */
    private class FakeCore(private val calls: MutableList<String>) : Core {
        var host: CoreHost? = null
        var refuse: String? = null
        override val proxyHost = "127.0.0.1"
        override val proxyPort = 4242
        override val proxyUsername = "user"
        override val proxyPassword = "secret"

        override fun start(hosts: List<String>, mode: String, brokerUrl: String, stateDir: String, host: CoreHost) {
            refuse?.let { throw Exception(it) }
            calls += "start hosts=$hosts mode=$mode broker=$brokerUrl state=$stateDir"
            this.host = host
        }

        override fun stop() {
            calls += "stop"
        }

        override fun reportFailure(host: String) {
            calls += "reportFailure $host"
        }

        override fun updateNetworkState(up: Boolean, fingerprint: String) {
            calls += "network up=$up fingerprint=$fingerprint"
        }
    }

    private class FakePlatform(private val calls: MutableList<String>) : Platform {
        var current = NetworkObservation(up = true, fingerprint = "wifi-1")
        var deliver: ((NetworkObservation) -> Unit)? = null
        val warnings = mutableListOf<String>()
        val key = InstallationKey {
            KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        }
        private var watches = 0

        override fun stateDir() = "/state"

        override fun installationKey() = key

        override fun watchNetwork(deliver: (NetworkObservation) -> Unit): AutoCloseable {
            val number = ++watches
            calls += "watch $number"
            this.deliver = deliver
            deliver(current)
            return AutoCloseable { calls += "unwatch $number" }
        }

        override fun warn(message: String, cause: Throwable?) {
            warnings += message
        }
    }

    private val calls = mutableListOf<String>()
    private val core = FakeCore(calls)
    private val platform = FakePlatform(calls)
    private var loads = 0
    private val controller = Controller { loads++; core }
    private val config = OpenRungConfig(hosts = listOf("api.example.org", "*.cdn.example.org"))

    @Test
    fun startConfiguresTheCoreThenSendsTheNetworkBaseline() {
        assertTrue(controller.start(config, platform))
        assertEquals(
            listOf(
                "start hosts=[api.example.org, *.cdn.example.org] mode=auto broker= state=/state",
                "watch 1",
                "network up=true fingerprint=wifi-1",
            ),
            calls,
        )
    }

    @Test
    fun laterNetworkChangesAreForwarded() {
        controller.start(config, platform)
        calls.clear()
        platform.deliver!!(NetworkObservation(up = false, fingerprint = ""))
        platform.deliver!!(NetworkObservation(up = true, fingerprint = "cell-2"))
        assertEquals(listOf("network up=false fingerprint=", "network up=true fingerprint=cell-2"), calls)
    }

    @Test
    fun everyModeAndTheBrokerOverrideReachTheCore() {
        for (mode in OpenRungMode.entries) {
            calls.clear()
            controller.start(OpenRungConfig(listOf("a.example"), mode, brokerUrl = "https://broker.example"), platform)
            assertEquals("start hosts=[a.example] mode=${mode.name.lowercase()} broker=https://broker.example state=/state", calls.first())
        }
    }

    @Test
    fun statesFollowTheCore() {
        assertEquals(OpenRungState.IDLE, controller.state.value)
        controller.start(config, platform)
        val expected = mapOf(
            "direct" to OpenRungState.DIRECT,
            "connecting" to OpenRungState.CONNECTING,
            "relayed" to OpenRungState.RELAYED,
            "failed" to OpenRungState.FAILED,
            "idle" to OpenRungState.IDLE,
        )
        for ((wire, state) in expected) {
            core.host!!.onState(wire)
            assertEquals(state, controller.state.value)
        }
        core.host!!.onState("relayed")
        core.host!!.onState("a state this wrapper does not know")
        assertEquals(OpenRungState.RELAYED, controller.state.value)
    }

    @Test
    fun aRestartReplacesTheNetworkWatchAndSendsANewBaseline() {
        controller.start(config, platform)
        calls.clear()
        platform.current = NetworkObservation(up = true, fingerprint = "cell-2")
        controller.start(OpenRungConfig(listOf("a.example"), OpenRungMode.ALWAYS), platform)
        assertEquals(
            listOf(
                "start hosts=[a.example] mode=always broker= state=/state",
                "unwatch 1",
                "watch 2",
                "network up=true fingerprint=cell-2",
            ),
            calls,
        )
    }

    @Test
    fun aRefusedConfigurationThrowsAndLeavesTheRunningOneAlone() {
        controller.start(config, platform)
        calls.clear()
        core.refuse = "no hosts are declared"
        val refused = assertThrows(IllegalArgumentException::class.java) {
            controller.start(OpenRungConfig(emptyList()), platform)
        }
        assertEquals("no hosts are declared", refused.message)
        assertEquals(emptyList<String>(), calls)
    }

    @Test
    fun stopEndsTheWatchAndTheCore() {
        controller.start(config, platform)
        calls.clear()
        controller.stop()
        controller.stop()
        assertEquals(listOf("unwatch 1", "stop", "stop"), calls)
    }

    @Test
    fun logLinesReachTheConfiguredLoggerAndNowhereElse() {
        val lines = mutableListOf<String>()
        controller.start(OpenRungConfig(listOf("a.example"), logger = lines::add), platform)
        core.host!!.onLog("connected")
        assertEquals(listOf("connected"), lines)

        controller.start(config, platform)
        core.host!!.onLog("dropped")
        assertEquals(listOf("connected"), lines)
    }

    @Test
    fun theCoreSignsWithTheInstallationKey() {
        controller.start(config, platform)
        assertEquals(91, core.host!!.publicKey().size)
        assertEquals(64, core.host!!.sign(ByteArray(32)).size)
        assertSame(platform.key, platform.installationKey())
    }

    @Test
    fun theProxyIsTheCoresAndTheCoreIsLoadedOnce() {
        val proxy = controller.proxy()!!
        assertEquals("127.0.0.1", proxy.host)
        assertEquals(4242, proxy.port)
        assertEquals("user", proxy.username)
        assertEquals("secret", proxy.password)
        controller.start(config, platform)
        controller.proxy()
        assertEquals(1, loads)
    }

    @Test
    fun theHelpersUseTheProxyOnlyWhileARelayCouldBeUsed() {
        // Asking never loads the core.
        assertNull(controller.routingProxy())
        assertEquals(0, loads)

        controller.proxy()
        assertNull("loaded but not started", controller.routingProxy())

        controller.start(config, platform)
        assertEquals(4242, controller.routingProxy()!!.port)
        controller.start(OpenRungConfig(listOf("a.example"), OpenRungMode.ALWAYS), platform)
        assertEquals(4242, controller.routingProxy()!!.port)

        // A refused configuration leaves the running one, and its routing, alone.
        core.refuse = "no hosts are declared"
        assertThrows(IllegalArgumentException::class.java) { controller.start(OpenRungConfig(emptyList()), platform) }
        assertEquals(4242, controller.routingProxy()!!.port)
        core.refuse = null

        controller.start(OpenRungConfig(emptyList(), OpenRungMode.OFF), platform)
        assertNull("off", controller.routingProxy())

        controller.start(config, platform)
        controller.stop()
        assertNull("stopped", controller.routingProxy())
    }

    @Test
    fun reportFailureReachesALoadedCoreAndNeverLoadsOne() {
        controller.reportFailure("api.example.org")
        assertEquals(0, loads)
        controller.start(config, platform)
        calls.clear()
        controller.reportFailure("api.example.org")
        assertEquals(listOf("reportFailure api.example.org"), calls)
    }

    @Test
    fun aCoreThatDoesNotLoadLeavesTheApplicationAlone() {
        for (failure in listOf<Throwable>(UnsatisfiedLinkError("no libgojni.so"), IllegalStateException("no loopback"))) {
            var attempts = 0
            val broken = Controller { attempts++; throw failure }
            val device = FakePlatform(mutableListOf())
            assertNull(broken.proxy())
            assertNull(broken.routingProxy())
            assertFalse(broken.start(config, device))
            assertFalse(broken.start(config, device))
            broken.reportFailure("api.example.org")
            broken.stop()
            assertEquals(OpenRungState.IDLE, broken.state.value)
            assertEquals(1, attempts)
            assertEquals(2, device.warnings.size)
        }
    }
}
