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
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Interceptor
import okhttp3.OkHttpClient

/**
 * Sends this client's HTTPS connections to the declared hosts through the OpenRung SDK. Call it
 * once, on the builder of the client the application shares, after the application's own proxy
 * settings if it has any:
 *
 * ```
 * val client = OkHttpClient.Builder()
 *     // ... the application's own configuration ...
 *     .openRung()
 *     .build()
 * ```
 *
 * What it sets:
 * - a proxy selector that sends `https` (and `wss`) requests for the declared hosts
 *   ([OpenRungConfig.hosts]) to the SDK's loopback proxy and leaves everything else to the
 *   platform's default selector, which is what a client uses when it is given none and is what
 *   applies the device's HTTP proxy setting. It replaces any proxy or proxy selector the
 *   application set before;
 * - a proxy authenticator that gives the SDK's proxy the credentials of this process, and gives
 *   no other proxy anything;
 * - two interceptors that report a TLS handshake failure on a new connection to the SDK
 *   ([OpenRung.reportFailure]), for the host that connection was for, and pass the failure on
 *   unchanged.
 *
 * What it never does: retry a request, change a timeout, or change what is sent or received.
 * A request that fails is the application's to retry; see the README for how long a first
 * connection to a blocked host can take.
 *
 * The helper can be applied at any time, before [OpenRung.start] too. While the SDK is not
 * started, is started in [OpenRungMode.OFF], or cannot run on this device, the client connects
 * as one with no proxy settings of its own does.
 */
public fun OkHttpClient.Builder.openRung(): OkHttpClient.Builder =
    OkHttpWiring(
        endpoint = OpenRung.controller::routingProxy,
        declared = OpenRung.controller::declares,
        reportFailure = OpenRung::reportFailure,
    ).applyTo(this)

/**
 * @param endpoint the SDK's proxy while connections should go through it, and null while they
 *   should not. It is asked for every new connection, so it must be cheap.
 * @param declared whether a host is one the SDK was asked to carry. Only connections to those
 *   go to the proxy. It is asked for every new connection as well.
 */
internal class OkHttpWiring(
    private val endpoint: () -> OpenRungProxy?,
    private val declared: (String) -> Boolean,
    private val reportFailure: (String) -> Unit,
) {
    /**
     * Where one call stands, kept by the network interceptor, which runs only once a connection
     * to the host exists. A call can connect more than once: a redirect sends it to another
     * host, an authentication challenge or a request timeout makes it ask again, and the client
     * itself opens a new connection when a reused one turns out dead.
     *
     * @property target what the call connects to next.
     * @property connected whether a connection to [target] exists.
     * @property exchangeFailure the last failure on an established connection.
     */
    private class Attempt(@Volatile var target: HttpUrl) {
        @Volatile var connected = false
        @Volatile var exchangeFailure: IOException? = null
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
            // tunnels. A host that is not declared the SDK would only dial direct itself, and in
            // between the application would lose its own name resolution and get the proxy's
            // errors in place of the network's. Both are left to the platform's selector, as
            // in a client that was given none, so the device's proxy setting still applies.
            // java.net.URI has no host for a name it does not take for a server name, one with
            // an underscore for instance, which the core and OkHttp both accept. OkHttp's own
            // reading of the URI gives the name the connection is for.
            val host = uri.host ?: uri.toHttpUrlOrNull()?.host
            val ours = uri.scheme.equals("https", ignoreCase = true) && host != null && declared(host)
            val chosen = if (ours) proxy() else null
            if (chosen != null) return listOf(chosen)
            return getDefault()?.select(uri)?.takeUnless { it.isEmpty() } ?: listOf(Proxy.NO_PROXY)
        }

        override fun connectFailed(uri: URI?, address: SocketAddress?, failure: IOException?) {
            // The platform's selector hears about its own proxies only.
            if (address != known?.proxy?.address()) getDefault()?.connectFailed(uri, address, failure)
        }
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
        val attempt = Attempt(chain.request().url)
        val request = chain.request().newBuilder().tag(Attempt::class.java, attempt).build()
        try {
            chain.proceed(request)
        } catch (failure: IOException) {
            val whileConnecting = !attempt.connected && failure !== attempt.exchangeFailure
            if (failure is SSLException && whileConnecting && attempt.target.isHttps && endpoint() != null) {
                reportFailure(attempt.target.host)
            }
            throw failure
        }
    }

    private val marker = Interceptor { chain ->
        val attempt = chain.request().tag(Attempt::class.java) ?: return@Interceptor chain.proceed(chain.request())
        attempt.connected = true
        val response = try {
            chain.proceed(chain.request())
        } catch (failure: IOException) {
            // This connection is finished. If the client opens another for the same request, a
            // failure there is a new connection's; if it does not, this failure is what the
            // call ends with, and it is remembered so that it is not taken for one.
            attempt.exchangeFailure = failure
            attempt.connected = false
            throw failure
        }
        // This exchange has its answer. If the call goes on (a redirect, a challenge, a request
        // the server asks to have again), whatever it connects to next is a new attempt: a
        // reused connection brings it back through here, and a failure before that belongs to
        // the connection being opened. A redirect also changes where that connection goes.
        //
        // What this cannot tell apart: an application interceptor added after the helper that
        // reads a response body itself and meets a TLS error in it. The helper goes on last.
        attempt.connected = false
        if (response.isRedirect) {
            response.header("Location")?.let(response.request.url::resolve)?.let { attempt.target = it }
        }
        response
    }

    fun applyTo(builder: OkHttpClient.Builder): OkHttpClient.Builder = builder
        .proxy(null)
        .proxySelector(selector)
        .proxyAuthenticator(authenticator)
        .addInterceptor(reporter)
        // First, so that it encloses every other network interceptor, whenever that one was
        // added: a failure in one of them (reading a response body, say) happens on an
        // established connection, and has to pass through the marker to be known as such.
        .apply { networkInterceptors().add(0, marker) }

    private companion object {
        const val PROXY_AUTHORIZATION = "Proxy-Authorization"
    }
}
