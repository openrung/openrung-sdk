// SPDX-License-Identifier: MPL-2.0

@file:JvmName("OpenRungOkHttp")

package org.openrung.sdk

import java.io.IOException
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.SocketAddress
import java.net.URI
import javax.net.ssl.SSLException
import okhttp3.Authenticator
import okhttp3.Credentials
import okhttp3.Interceptor
import okhttp3.OkHttpClient

/**
 * Sends this client's HTTPS connections through the OpenRung SDK. Call it once, on the builder of
 * the client the application shares, after the application's own proxy settings if it has any:
 *
 * ```
 * val client = OkHttpClient.Builder()
 *     // ... the application's own configuration ...
 *     .openRung()
 *     .build()
 * ```
 *
 * What it sets:
 * - a proxy selector that sends `https` (and `wss`) requests to the SDK's loopback proxy and
 *   everything else direct, replacing any proxy or proxy selector set before;
 * - a proxy authenticator that gives the SDK's proxy the credentials of this process, and gives
 *   no other proxy anything;
 * - two interceptors that report a TLS handshake failure on a new connection to the SDK
 *   ([OpenRung.reportFailure]) and pass the failure on unchanged.
 *
 * What it never does: retry a request, change a timeout, or change what is sent or received.
 * A request that fails is the application's to retry; see the README for how long a first
 * connection to a blocked host can take.
 *
 * The helper can be applied at any time, before [OpenRung.start] too. While the SDK is not
 * started, is started in [OpenRungMode.OFF], or cannot run on this device, the client connects
 * exactly as it would without the helper.
 */
public fun OkHttpClient.Builder.openRung(): OkHttpClient.Builder =
    OkHttpWiring(endpoint = OpenRung.controller::routingProxy, reportFailure = OpenRung::reportFailure).applyTo(this)

/**
 * @param endpoint the SDK's proxy while connections should go through it, and null while they
 *   should not. It is asked for every new connection, so it must be cheap.
 */
internal class OkHttpWiring(
    private val endpoint: () -> OpenRungProxy?,
    private val reportFailure: (String) -> Unit,
) {
    /** Set by the network interceptor, which runs only once a connection to the host exists. */
    private class Attempt {
        @Volatile var connected = false
    }

    /** The proxy and its credentials, once the SDK has been seen started. They never change. */
    private class Known(val credentials: OpenRungProxy) {
        val proxy = Proxy(Proxy.Type.HTTP, InetSocketAddress(credentials.host, credentials.port))
    }

    @Volatile private var known: Known? = null

    /** The proxy for a new connection, or null for a direct one. */
    private fun proxy(): Proxy? {
        val current = endpoint() ?: return null
        return (known ?: Known(current).also { known = it }).proxy
    }

    private val selector = object : ProxySelector() {
        override fun select(uri: URI?): List<Proxy> {
            requireNotNull(uri) { "uri must not be null" }
            // Plain HTTP through an HTTP proxy is not a tunnel, and the SDK's proxy carries only
            // tunnels. It goes direct.
            val chosen = if (uri.scheme.equals("https", ignoreCase = true)) proxy() else null
            return listOf(chosen ?: Proxy.NO_PROXY)
        }

        override fun connectFailed(uri: URI?, address: SocketAddress?, failure: IOException?) = Unit
    }

    private val authenticator = Authenticator { route, response ->
        // A connection chosen for the proxy still authenticates if the SDK is stopped meanwhile.
        val known = known
        when {
            known == null || route == null || route.proxy != known.proxy -> null
            // The proxy has already refused these credentials; asking again would loop.
            response.request.header(PROXY_AUTHORIZATION) != null -> null
            else -> response.request.newBuilder()
                .header(PROXY_AUTHORIZATION, Credentials.basic(known.credentials.username, known.credentials.password))
                .build()
        }
    }

    /**
     * Reports what only the application can see. TLS is end to end, so the SDK's proxy cannot
     * tell a handshake that failed (a certificate that does not belong to the host, say) from
     * one that succeeded. Failures on an established connection are not reported: an idle
     * connection being reset is ordinary, and says nothing about the path.
     */
    private val reporter = Interceptor { chain ->
        val attempt = Attempt()
        val request = chain.request().newBuilder().tag(Attempt::class.java, attempt).build()
        try {
            chain.proceed(request)
        } catch (failure: IOException) {
            if (failure is SSLException && !attempt.connected && request.isHttps && endpoint() != null) {
                reportFailure(request.url.host)
            }
            throw failure
        }
    }

    private val marker = Interceptor { chain ->
        chain.request().tag(Attempt::class.java)?.connected = true
        chain.proceed(chain.request())
    }

    fun applyTo(builder: OkHttpClient.Builder): OkHttpClient.Builder = builder
        .proxy(null)
        .proxySelector(selector)
        .proxyAuthenticator(authenticator)
        .addInterceptor(reporter)
        .addNetworkInterceptor(marker)

    private companion object {
        const val PROXY_AUTHORIZATION = "Proxy-Authorization"
    }
}
