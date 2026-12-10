// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * Hands values to a receiver one at a time and in order, on a thread of its own, and stops for
 * good when it is closed: once [close] has returned, the receiver is not called again. A value
 * that was waiting is dropped, and a call that was under way has finished.
 */
internal class Outbox<T>(threadName: String, private val receiver: (T) -> Unit) : AutoCloseable {
    private val worker: ExecutorService = Executors.newSingleThreadExecutor { task ->
        Thread(task, threadName).apply { isDaemon = true }
    }
    private val delivering = Any()
    @Volatile private var closed = false

    fun post(value: T) {
        if (closed) return
        try {
            worker.execute { synchronized(delivering) { if (!closed) receiver(value) } }
        } catch (_: RejectedExecutionException) {
            // Closed in the meantime.
        }
    }

    override fun close() {
        closed = true
        worker.shutdown()
        // Wait out a call that is under way. Any later one sees the mark.
        synchronized(delivering) {}
    }
}

/**
 * Watches the network the application's own connections use (the system's default network, which
 * is the user's VPN when one is on) and reports each change of it.
 *
 * The current network is delivered on the caller's thread before the constructor returns. Later
 * changes are delivered one at a time, in order, on a thread of this observer's, so a slow
 * receiver never holds up the system's callback thread. Nothing is delivered once [close] has
 * returned, so an observer that replaces this one is never overtaken by it.
 */
internal class NetworkObserver(
    context: Context,
    private val warn: (String, Throwable?) -> Unit,
    private val deliver: (NetworkObservation) -> Unit,
) : AutoCloseable {
    private val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val lock = Any()
    private var last: NetworkObservation? = null
    private var registered = false
    private var closed = false
    private val outbox = Outbox("openrung-network", deliver)

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            // From Android 8 the capabilities always follow at once. Before that they may not,
            // so they are asked for here.
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                publish(observation(network, connectivity.getNetworkCapabilities(network)))
            }
        }

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            publish(observation(network, capabilities))
        }

        override fun onLost(network: Network) {
            // For the default network this means no network took its place.
            publish(DOWN)
        }
    }

    init {
        synchronized(lock) {
            val current = try {
                val network = connectivity.activeNetwork
                if (network == null) DOWN else observation(network, connectivity.getNetworkCapabilities(network))
            } catch (failure: SecurityException) {
                // The application removed ACCESS_NETWORK_STATE. Without it a change of network
                // goes unnoticed; say the one thing that is safe to say.
                warn("cannot observe the network without ACCESS_NETWORK_STATE", failure)
                UNKNOWN
            }
            last = current
            deliver(current)
            try {
                connectivity.registerDefaultNetworkCallback(callback)
                registered = true
            } catch (failure: RuntimeException) {
                warn("cannot watch the network for changes", failure)
            }
        }
    }

    private fun publish(observation: NetworkObservation) = synchronized(lock) {
        if (closed || observation == last) return
        last = observation
        outbox.post(observation)
    }

    override fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            if (registered) {
                try {
                    connectivity.unregisterNetworkCallback(callback)
                } catch (_: RuntimeException) {
                    // Already gone.
                }
            }
        }
        // Outside the lock, so the system's callback thread is not held while a delivery ends.
        outbox.close()
    }

    internal companion object {
        val DOWN = NetworkObservation(up = false, fingerprint = "")
        val UNKNOWN = NetworkObservation(up = true, fingerprint = "unknown")

        // android.net.NetworkCapabilities.TRANSPORT_*: cellular, Wi-Fi, Bluetooth, Ethernet, VPN,
        // Wi-Fi Aware, LoWPAN, test, USB, Thread, satellite.
        private const val MAX_TRANSPORT = 10

        fun observation(network: Network, capabilities: NetworkCapabilities?): NetworkObservation {
            val transports = capabilities?.let { held -> (0..MAX_TRANSPORT).filter(held::hasTransport) }.orEmpty()
            val captivePortal = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL) == true
            return NetworkObservation(up = true, fingerprint = fingerprint(network.networkHandle, transports, captivePortal))
        }

        /**
         * What tells one network from another, and nothing that changes while the device stays
         * on the same one: a change clears what the SDK has learned about the direct path, so a
         * fingerprint that flickered would cost a slow first request each time.
         *
         * The handle is new for every connection the system makes. The captive-portal bit is
         * there because signing in to a portal changes what the same network lets through.
         */
        fun fingerprint(handle: Long, transports: List<Int>, captivePortal: Boolean): String =
            "$handle|${transports.joinToString(",")}|${if (captivePortal) "portal" else ""}"
    }
}
