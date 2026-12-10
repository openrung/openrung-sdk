// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.openrung.sdk.OpenRungConfig
import org.openrung.sdk.OpenRungMode
import org.openrung.sdk.OpenRungProxy
import org.openrung.sdk.OpenRungState

/** One observation of the device's network. The fingerprint only has to differ between networks. */
internal data class NetworkObservation(val up: Boolean, val fingerprint: String)

/** What the controller needs from the device. The real one is [AndroidPlatform]. */
internal interface Platform {
    /** A private directory for what the core keeps between runs. */
    fun stateDir(): String

    fun installationKey(): InstallationKey

    /**
     * Calls [deliver] with the current network before it returns, and again on every change,
     * one call at a time and in order, until the result is closed.
     */
    fun watchNetwork(deliver: (NetworkObservation) -> Unit): AutoCloseable

    fun warn(message: String, cause: Throwable?)
}

/**
 * The SDK's lifecycle, kept apart from Android so it can be tested: the core is loaded once, on
 * first need, and a core that cannot be loaded leaves the application exactly as it was.
 */
internal class Controller(private val loadCore: () -> Core) {
    private val states = MutableStateFlow(OpenRungState.IDLE)
    val state: StateFlow<OpenRungState> = states.asStateFlow()

    private val lock = Any()
    private var loaded = false
    @Volatile private var core: Core? = null
    @Volatile private var endpoint: OpenRungProxy? = null
    // The declared hosts while the SDK is started in a mode that can use a relay, and null
    // otherwise.
    @Volatile private var declared: DeclaredHosts? = null
    private var loadFailure: Throwable? = null
    private var network: AutoCloseable? = null

    // The application's logger gets its own thread. The core reports a log line from inside
    // whatever call produced it, on that call's thread, and some of those calls are made while
    // this class holds its lock or waits for another thread. A logger run there could block
    // the core, and one that called back into the SDK could wait for that lock for ever.
    private val logs by lazy { Outbox<() -> Unit>("openrung-log") { it() } }

    /** The core, or null when it cannot run here. It is loaded once; a failure is final. */
    private fun core(): Core? = synchronized(lock) {
        if (!loaded) {
            loaded = true
            try {
                core = loadCore().also {
                    endpoint = OpenRungProxy(it.proxyHost, it.proxyPort, it.proxyUsername, it.proxyPassword)
                }
            } catch (failure: LinkageError) {
                loadFailure = failure
            } catch (failure: Exception) {
                loadFailure = failure
            }
        }
        core
    }

    /** The loopback proxy, loading the core if this is the first need of it. */
    fun proxy(): OpenRungProxy? {
        endpoint?.let { return it }
        core()
        return endpoint
    }

    /**
     * The loopback proxy while the SDK is started in a mode that can use a relay, and null
     * otherwise: stopped, never started, started in "off", or unable to run here. In those
     * states nothing could ever be relayed, so the helpers leave the application's connections
     * exactly as they would be without the SDK. Never loads the core and never blocks.
     */
    fun routingProxy(): OpenRungProxy? = if (declared != null) endpoint else null

    /**
     * Whether [host] is one of the declared hosts of a started SDK that can use a relay. The
     * helpers hand the proxy connections to these hosts only; every other connection is left
     * exactly as it would be without the SDK. Never loads the core and never blocks.
     */
    fun declares(host: String): Boolean = declared?.matches(host) == true

    fun start(config: OpenRungConfig, platform: Platform): Boolean = synchronized(lock) {
        val core = core() ?: run {
            platform.warn("the OpenRung core is unavailable on this device; connections go direct", loadFailure)
            return false
        }
        val key = platform.installationKey()
        val host = object : CoreHost {
            override fun publicKey(): ByteArray = key.publicKey()
            override fun sign(digest: ByteArray): ByteArray = key.sign(digest)
            override fun onLog(line: String) {
                val logger = config.logger ?: return
                logs.post {
                    try {
                        logger(line)
                    } catch (_: Exception) {
                        // A logger that fails must not take the application down with it.
                    }
                }
            }
            override fun onState(state: String) {
                // The core reports every change in order, across restarts too, so the last value
                // set here is always the current one.
                OpenRungState.entries.firstOrNull { it.wire == state }?.let { states.value = it }
            }
        }
        try {
            core.start(
                hosts = config.hosts,
                mode = config.mode.wire,
                brokerUrl = config.brokerUrl.orEmpty(),
                stateDir = platform.stateDir(),
                disableTelemetry = !config.telemetry,
                host = host,
            )
        } catch (refused: Exception) {
            // The core refuses only a configuration, and keeps the one it had.
            throw IllegalArgumentException(refused.message ?: "the configuration was refused", refused)
        }
        // The first observation after a start is the core's baseline, and only a later one that
        // differs counts as a change of network. watchNetwork delivers the current network
        // before it returns, so a real change can never be mistaken for the baseline.
        network?.close()
        network = platform.watchNetwork { core.updateNetworkState(it.up, it.fingerprint) }
        declared = if (config.mode != OpenRungMode.OFF) DeclaredHosts(config.hosts) else null
        true
    }

    fun stop(): Unit = synchronized(lock) {
        declared = null
        network?.close()
        network = null
        core?.stop()
    }

    fun reportFailure(host: String) {
        // A core that was never loaded has no configuration, so there is nothing to tell it.
        core?.reportFailure(host)
    }
}
