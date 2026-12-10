// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import java.security.KeyPairGenerator
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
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
        var onNetwork: (() -> Unit)? = null
        override val proxyHost = "127.0.0.1"
        override val proxyPort = 4242
        override val proxyUsername = "user"
        override val proxyPassword = "secret"

        var telemetryDisabled: Boolean? = null

        override fun start(
            hosts: List<String>,
            mode: String,
            brokerUrl: String,
            stateDir: String,
            disableTelemetry: Boolean,
            host: CoreHost,
        ) {
            refuse?.let { throw Exception(it) }
            calls += "start hosts=$hosts mode=$mode broker=$brokerUrl state=$stateDir"
            telemetryDisabled = disableTelemetry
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
            onNetwork?.invoke()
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
    fun telemetryIsOnUnlessTheConfigurationTurnsItOff() {
        controller.start(config, platform)
        assertEquals(false, core.telemetryDisabled)

        controller.start(OpenRungConfig(listOf("a.example"), telemetry = false), platform)
        assertEquals(true, core.telemetryDisabled)

        // The choice belongs to each configuration: a later one without it has telemetry again.
        controller.start(OpenRungConfig(listOf("a.example"), OpenRungMode.ALWAYS), platform)
        assertEquals(false, core.telemetryDisabled)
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
    fun logLinesReachTheConfiguredLoggerInOrderOnAThreadOfItsOwn() {
        val lines = CopyOnWriteArrayList<String>()
        val threads = CopyOnWriteArrayList<Thread>()
        val last = CountDownLatch(1)
        controller.start(
            OpenRungConfig(
                listOf("a.example"),
                logger = { line ->
                    lines += line
                    threads += Thread.currentThread()
                    if (line == "line 49") last.countDown()
                },
            ),
            platform,
        )
        val first = core.host!!
        repeat(50) { first.onLog("line $it") }

        // A configuration without a logger discards its lines.
        controller.start(config, platform)
        core.host!!.onLog("dropped")

        assertTrue(last.await(5, TimeUnit.SECONDS))
        assertEquals((0 until 50).map { "line $it" }, lines.toList())
        assertEquals(1, threads.distinct().size)
        assertFalse("never on the thread the core reported it from", Thread.currentThread() in threads)
    }

    @Test
    fun aLoggerThatFailsHarmsNothing() {
        // On Android an exception that escapes a thread ends the application.
        val escaped = CopyOnWriteArrayList<Throwable>()
        val before = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { _, failure -> escaped += failure }
        try {
            val second = CountDownLatch(1)
            controller.start(
                OpenRungConfig(listOf("a.example"), logger = { line -> if (line == "first") error("logger failed") else second.countDown() }),
                platform,
            )
            core.host!!.onLog("first")
            core.host!!.onLog("second")
            assertTrue(second.await(5, TimeUnit.SECONDS))
            assertEquals(emptyList<Throwable>(), escaped.toList())
        } finally {
            Thread.setDefaultUncaughtExceptionHandler(before)
        }
    }

    @Test
    fun aLoggerThatCallsBackIntoTheSdkCannotBlockAStop() {
        // The core reports a log line from inside the call that produced it. Here that call is
        // a network delivery, which a stop waits for while it holds the controller's lock; the
        // logger then asks the controller for something that needs the same lock.
        var post: (NetworkObservation) -> Unit = {}
        val device = object : Platform by platform {
            override fun watchNetwork(deliver: (NetworkObservation) -> Unit): AutoCloseable {
                deliver(platform.current)
                return Outbox("test-network", deliver).also { post = it::post }
            }
        }
        val logged = CountDownLatch(1)
        controller.start(
            OpenRungConfig(listOf("a.example"), logger = { controller.stop(); logged.countDown() }),
            device,
        )

        val delivering = CountDownLatch(1)
        val release = CountDownLatch(1)
        core.onNetwork = {
            delivering.countDown()
            release.await()
            core.host!!.onLog("network changed")
        }
        post(NetworkObservation(up = true, fingerprint = "cell-2"))
        assertTrue(delivering.await(5, TimeUnit.SECONDS))

        val stopped = CountDownLatch(1)
        thread(isDaemon = true) {
            controller.stop()
            stopped.countDown()
        }
        Thread.sleep(200) // the stop now holds the lock and waits for the delivery
        release.countDown()

        assertTrue("stop returned", stopped.await(5, TimeUnit.SECONDS))
        assertTrue("the logger ran", logged.await(5, TimeUnit.SECONDS))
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
    fun theHelpersAreToldWhichHostsAreDeclaredOnlyWhileARelayCouldBeUsed() {
        val hosts = listOf("api.example.org", "*.cdn.example.org")
        assertFalse("not started", controller.declares("api.example.org"))
        assertEquals(0, loads)

        controller.start(OpenRungConfig(hosts), platform)
        assertTrue(controller.declares("API.example.org"))
        assertTrue(controller.declares("a.cdn.example.org"))
        assertFalse(controller.declares("cdn.example.org"))
        assertFalse(controller.declares("elsewhere.example"))

        // A later start replaces the hosts.
        controller.start(OpenRungConfig(listOf("other.example"), OpenRungMode.ALWAYS), platform)
        assertFalse(controller.declares("api.example.org"))
        assertTrue(controller.declares("other.example"))

        // A refused configuration leaves the running one's hosts alone.
        core.refuse = "malformed"
        assertThrows(IllegalArgumentException::class.java) { controller.start(OpenRungConfig(listOf("*.org")), platform) }
        assertTrue(controller.declares("other.example"))
        assertFalse(controller.declares("a.org"))
        core.refuse = null

        controller.start(OpenRungConfig(hosts, OpenRungMode.OFF), platform)
        assertFalse("off", controller.declares("api.example.org"))

        controller.start(OpenRungConfig(hosts), platform)
        controller.stop()
        assertFalse("stopped", controller.declares("api.example.org"))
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
