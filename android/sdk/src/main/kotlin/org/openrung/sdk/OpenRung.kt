// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk

import android.content.Context
import kotlinx.coroutines.flow.StateFlow
import org.openrung.sdk.internal.AndroidPlatform
import org.openrung.sdk.internal.Controller
import org.openrung.sdk.internal.GoCore

/** How connections to the declared hosts are routed. Every other host goes direct in every mode. */
public enum class OpenRungMode(internal val wire: String) {
    /** A declared host is tried direct first and goes through a relay once the direct path has failed. */
    AUTO("auto"),

    /**
     * Every connection to a declared host goes through a relay. It waits for one and fails when
     * none can be reached; it never falls back to the direct path. The relay connection is
     * established when the SDK is started, not when it is first needed. The one exception is a
     * connection to port 80: plain HTTP is something a relay could read, so it always goes direct.
     */
    ALWAYS("always"),

    /**
     * Everything goes direct, and neither a broker nor a relay is ever contacted. The helper
     * leaves the application's connections as they are without the SDK.
     */
    OFF("off"),
}

/** The SDK's condition, for an application to show. */
public enum class OpenRungState(internal val wire: String) {
    /** Not started. The helper leaves the application's connections as they are without the SDK. */
    IDLE("idle"),

    /** Started, and no relay connection is open or wanted. */
    DIRECT("direct"),

    /** A relay connection is being established. */
    CONNECTING("connecting"),

    /** A relay connection is up; the declared hosts that need it are carried through it. */
    RELAYED("relayed"),

    /**
     * No relay could be reached. Direct traffic is unaffected; a declared host that needs a relay
     * fails until a later attempt succeeds.
     */
    FAILED("failed"),
}

/**
 * What [OpenRung.start] needs.
 *
 * @property hosts the application's own backends: exact host names, or `*.suffix` for every name
 *   below a suffix (the suffix itself is a separate entry). Only these are ever carried through a
 *   relay. Addresses, ports, URLs and patterns for a whole top-level domain are refused.
 * @property mode see [OpenRungMode].
 * @property brokerUrl a broker to use in place of the built-in ones, for testing against a
 *   deployment of your own. Leave it null otherwise.
 * @property telemetry whether the SDK reports the outcome of its relay connections to the broker.
 *   It is on by default. With false nothing is recorded, kept or sent, the public-address lookup
 *   that labels the reports is not made, no client identifier is created, and requests to the
 *   broker carry no client or session identifier. Relaying works the same either way. The README
 *   lists what the reports carry.
 * @property logger receives the connection engine's log lines, and one line for each connection
 *   that a relay carries, in order, on a thread of the SDK's
 *   that is used for nothing else, so it may take its time and may call back into [OpenRung].
 *   The lines name relays and broker endpoints, never the destinations of the application's
 *   traffic. Null discards them, which is what a release build wants. It is the last parameter,
 *   so it can be written as a trailing lambda.
 */
public class OpenRungConfig @JvmOverloads constructor(
    public val hosts: List<String>,
    public val mode: OpenRungMode = OpenRungMode.AUTO,
    public val brokerUrl: String? = null,
    public val telemetry: Boolean = true,
    public val logger: ((String) -> Unit)? = null,
) {
    /**
     * The four parameters the configuration had before [telemetry], in their order, for callers
     * that pass the logger as the fourth argument. Telemetry is on.
     */
    public constructor(
        hosts: List<String>,
        mode: OpenRungMode,
        brokerUrl: String?,
        logger: ((String) -> Unit)?,
    ) : this(hosts, mode, brokerUrl, true, logger)
}

/**
 * The SDK's loopback proxy, for an HTTP stack the OkHttp helper does not cover. The one port
 * speaks HTTP `CONNECT` and SOCKS5, and both require the credentials, which are generated for
 * this process and are worthless outside it.
 *
 * Hand the proxy host names, not addresses the application resolved itself: a declared host is
 * recognised by its name.
 */
public class OpenRungProxy internal constructor(
    public val host: String,
    public val port: Int,
    public val username: String,
    public val password: String,
)

/**
 * The OpenRung SDK. One per process; every member is safe to call from any thread.
 *
 * The SDK keeps the application's own backends reachable when the direct path to them is refused.
 * It is in-app and proxy-only: point the application's HTTP client at it (for OkHttp, with
 * [openRung]) and declare the backends in [OpenRungConfig.hosts].
 */
public object OpenRung {
    internal val controller = Controller(loadCore = ::GoCore)

    /** The current state, and every later one. It starts as [OpenRungState.IDLE]. */
    @JvmStatic
    public val state: StateFlow<OpenRungState> get() = controller.state

    /**
     * The loopback proxy, or null when the SDK cannot run on this device. It is available before
     * [start] and after [stop], and carries direct traffic then.
     */
    @JvmStatic
    public val proxy: OpenRungProxy? get() = controller.proxy()

    /**
     * Starts the SDK, or replaces the configuration of a started one.
     *
     * The first call in a process loads the SDK's native library, which takes a moment; call it
     * off the main thread if start-up time matters.
     *
     * What starting sets off depends on the mode. In [OpenRungMode.AUTO] it contacts nothing:
     * that waits until a declared host needs a relay. In [OpenRungMode.ALWAYS] the relay
     * connection is established at once, so a broker, a relay and, unless
     * [OpenRungConfig.telemetry] is false, a public-address lookup service are contacted from
     * this call on. In [OpenRungMode.OFF] nothing ever is. The README lists what is contacted,
     * and what the engine's telemetry carries.
     *
     * @return false when the SDK cannot run on this device (its native library did not load).
     *   The application's networking is unaffected: connections made through the helper go
     *   direct, as if the SDK were absent.
     * @throws IllegalArgumentException for a configuration the SDK refuses, such as no declared
     *   hosts or a malformed host pattern. A started SDK then keeps its earlier configuration.
     */
    @JvmStatic
    public fun start(context: Context, config: OpenRungConfig): Boolean =
        controller.start(config, AndroidPlatform(context.applicationContext))

    /**
     * Ends the relay connection and forgets the configuration. Connections that were going
     * through a relay are closed; everything else carries on, direct.
     */
    @JvmStatic
    public fun stop(): Unit = controller.stop()

    /**
     * Reports that a connection to [host] failed in a way the SDK cannot see, because TLS is end
     * to end between the application and its backend: a certificate that does not belong to the
     * host, for example. In [OpenRungMode.AUTO] a declared host is then treated like one whose
     * direct connection failed, and later connections to it use a relay until the network
     * changes. Nothing is retried.
     *
     * The OkHttp helper does this by itself for TLS handshake failures. Call it for failures of
     * another HTTP stack, or for a signal only the application has.
     */
    @JvmStatic
    public fun reportFailure(host: String): Unit = controller.reportFailure(host)
}
