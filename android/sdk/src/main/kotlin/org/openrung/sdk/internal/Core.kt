// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import org.openrung.sdk.binding.Binding
import org.openrung.sdk.binding.Config
import org.openrung.sdk.binding.Host

/** The SDK core as the wrapper uses it. The real one is the Go core; tests replace it. */
internal interface Core {
    val proxyHost: String
    val proxyPort: Int
    val proxyUsername: String
    val proxyPassword: String

    /** Throws when the core refuses the configuration. */
    fun start(
        hosts: List<String>,
        mode: String,
        brokerUrl: String,
        stateDir: String,
        disableTelemetry: Boolean,
        host: CoreHost,
    )

    fun stop()

    fun reportFailure(host: String)

    fun updateNetworkState(up: Boolean, fingerprint: String)
}

/** What the core calls back into, from threads of its own. */
internal interface CoreHost {
    fun publicKey(): ByteArray

    fun sign(digest: ByteArray): ByteArray

    fun onState(state: String)

    fun onLog(line: String)
}

/**
 * The Go core, through its gomobile binding. Constructing it loads the native library and binds
 * the loopback proxy, and throws ([LinkageError] or [Exception]) when either fails.
 */
internal class GoCore : Core {
    private val sdk = Binding.shared()

    override val proxyHost: String get() = sdk.proxyHost()
    override val proxyPort: Int get() = sdk.proxyPort().toInt()
    override val proxyUsername: String get() = sdk.proxyUsername()
    override val proxyPassword: String get() = sdk.proxyPassword()

    override fun start(
        hosts: List<String>,
        mode: String,
        brokerUrl: String,
        stateDir: String,
        disableTelemetry: Boolean,
        host: CoreHost,
    ) {
        val config = Config().apply {
            this.hosts = hosts.joinToString("\n")
            this.mode = mode
            this.brokerURL = brokerUrl
            this.stateDir = stateDir
            this.disableTelemetry = disableTelemetry
        }
        sdk.start(config, object : Host {
            override fun publicKey(): ByteArray = host.publicKey()
            override fun sign(digest: ByteArray): ByteArray = host.sign(digest)
            override fun onState(state: String) = host.onState(state)
            override fun onLog(line: String) = host.onLog(line)
        })
    }

    override fun stop() = sdk.stop()

    override fun reportFailure(host: String) = sdk.reportFailure(host)

    override fun updateNetworkState(up: Boolean, fingerprint: String) = sdk.updateNetworkState(up, fingerprint)
}
