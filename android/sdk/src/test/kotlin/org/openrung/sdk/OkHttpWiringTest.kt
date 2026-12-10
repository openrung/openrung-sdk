// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk

import java.io.IOException
import java.net.ConnectException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ProxySelector
import java.net.SocketAddress
import java.net.URI
import java.net.UnknownHostException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLException
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException
import okhttp3.Address
import okhttp3.CertificatePinner
import okhttp3.Dns
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.Route
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** The helper, on a real OkHttp client, between a stand-in for the SDK's proxy and a TLS backend. */
class OkHttpWiringTest {
    private val certificate = HeldCertificate.Builder().addSubjectAlternativeName("localhost").build()
    private val backendTls = HandshakeCertificates.Builder().heldCertificate(certificate).build()
    private val trusting = HandshakeCertificates.Builder().addTrustedCertificate(certificate.certificate).build()

    // Trusts some other certificate: what an application sees when something else answers in
    // its backend's place.
    private val distrusting = HandshakeCertificates.Builder()
        .addTrustedCertificate(HeldCertificate.Builder().build().certificate)
        .build()

    // The tests about what a client does after a response pin HTTP/1.1, where "this connection
    // is finished" is something the response says. Over HTTP/2 the client learns it from the
    // connection, a moment later or earlier, and which path it then takes is a matter of timing.
    private val http1 = listOf(Protocol.HTTP_1_1)

    private val backend = MockWebServer()
    private val plainBackend = MockWebServer()
    private val proxy = FakeProxy()
    private val reported = CopyOnWriteArrayList<String>()
    private var endpointLookups = 0
    private var endpoint: OpenRungProxy? = null

    // The backend is "localhost" to the client, and declared unless a test says otherwise.
    private var declaredHosts = setOf("localhost")

    @Before
    fun start() {
        backend.useHttps(backendTls.sslSocketFactory(), false)
        backend.start()
        plainBackend.start()
        endpoint = OpenRungProxy("127.0.0.1", proxy.port, proxy.username, proxy.password)
    }

    @After
    fun stop() {
        backend.shutdown()
        plainBackend.shutdown()
        proxy.close()
    }

    /** A client that trusts the backend, with the helper applied the way an application applies it. */
    private fun client(configure: OkHttpClient.Builder.() -> Unit = {}): OkHttpClient =
        OkHttpClient.Builder()
            .sslSocketFactory(trusting.sslSocketFactory(), trusting.trustManager)
            .readTimeout(5, TimeUnit.SECONDS)
            .apply(configure)
            .let {
                OkHttpWiring(
                    endpoint = { endpointLookups++; endpoint },
                    declared = { it in declaredHosts },
                    reportFailure = reported::add,
                ).applyTo(it)
            }
            .build()

    private fun OkHttpClient.get(server: MockWebServer): String =
        newCall(Request.Builder().url(server.url("/")).build()).execute().use { it.body!!.string() }

    private val connectLine get() = "CONNECT localhost:${backend.port} HTTP/1.1"

    @Test
    fun httpsGoesThroughTheProxyWithCredentialsOnTheFirstRequest() {
        backend.enqueue(MockResponse().setBody("hello"))
        assertEquals("hello", client().get(backend))
        // One CONNECT, already authorized: no round trip through a 407.
        assertEquals(listOf(FakeProxy.Request(connectLine, authorized = true)), proxy.requests.toList())
        assertEquals(emptyList<String>(), reported.toList())
    }

    @Test
    fun theProxyIsGivenTheHostNameAndNothingIsResolvedLocally() {
        backend.enqueue(MockResponse().setBody("hello"))
        val noDns = object : Dns {
            override fun lookup(hostname: String): List<InetAddress> = throw UnknownHostException("no DNS in this test: $hostname")
        }
        assertEquals("hello", client { dns(noDns) }.get(backend))
        assertEquals(connectLine, proxy.requests.single().line)
    }

    @Test
    fun plainHttpGoesDirect() {
        plainBackend.enqueue(MockResponse().setBody("plain"))
        assertEquals("plain", client().get(plainBackend))
        assertTrue(proxy.requests.isEmpty())
    }

    @Test
    fun anUndeclaredHostGoesDirectWithTheApplicationsOwnNameResolution() {
        declaredHosts = setOf("api.example.org")
        backend.enqueue(MockResponse().setBody("hello"))
        val lookups = CopyOnWriteArrayList<String>()
        val recording = object : Dns {
            override fun lookup(hostname: String): List<InetAddress> = Dns.SYSTEM.lookup(hostname).also { lookups += hostname }
        }
        assertEquals("hello", client { dns(recording) }.get(backend))
        assertTrue(proxy.requests.isEmpty())
        assertEquals(listOf("localhost"), lookups.toList())
    }

    @Test
    fun anUndeclaredHostFailsWithTheNetworksOwnErrors() {
        declaredHosts = setOf("api.example.org")
        val noDns = object : Dns {
            override fun lookup(hostname: String): List<InetAddress> = throw UnknownHostException(hostname)
        }
        assertThrows(UnknownHostException::class.java) { client { dns(noDns) }.get(backend) }

        // Nothing listens where the backend was.
        val closed = backend.url("/")
        backend.shutdown()
        assertThrows(ConnectException::class.java) {
            client().newCall(Request.Builder().url(closed).build()).execute()
        }
        assertTrue(proxy.requests.isEmpty())
        assertEquals(emptyList<String>(), reported.toList())
    }

    @Test
    fun aDeclaredNameThatJavaNetUriDoesNotTakeForAHostStillGoesThroughTheProxy() {
        // The core accepts an underscore in a declared name and so does OkHttp, but
        // java.net.URI, which is what a proxy selector is given, reports no host for it.
        declaredHosts = setOf("api_test.example.org")
        val uri = "https://api_test.example.org/".toHttpUrl().toUri()
        assertNull(uri.host)
        val selector = client().proxySelector
        assertEquals(java.net.Proxy.Type.HTTP, selector.select(uri).single().type())
        assertEquals(
            listOf(java.net.Proxy.NO_PROXY),
            selector.select("https://other_name.example.org/".toHttpUrl().toUri()),
        )
    }

    @Test
    fun whatTheSdkDoesNotCarryIsLeftToThePlatformsProxySelector() {
        // The platform's selector is what applies the device's proxy setting.
        val deviceProxy = java.net.Proxy(java.net.Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", 9))
        val asked = CopyOnWriteArrayList<URI>()
        val failed = CopyOnWriteArrayList<SocketAddress>()
        val platform = object : ProxySelector() {
            override fun select(uri: URI): List<java.net.Proxy> = listOf(deviceProxy).also { asked += uri }
            override fun connectFailed(uri: URI, address: SocketAddress, failure: IOException) { failed += address }
        }
        val before = ProxySelector.getDefault()
        ProxySelector.setDefault(platform)
        try {
            val selector = client().proxySelector
            val declared = URI("https://localhost/")
            val undeclared = URI("https://elsewhere.example/")
            val plain = URI("http://localhost/")

            assertEquals(java.net.Proxy.Type.HTTP, selector.select(declared).single().type())
            assertTrue(selector.select(declared).single() != deviceProxy)
            assertEquals(listOf(deviceProxy), selector.select(undeclared))
            assertEquals(listOf(deviceProxy), selector.select(plain))
            assertEquals(listOf(undeclared, plain), asked.toList())

            // A failure of the SDK's proxy is not the platform's business; one of its own is.
            val failure = IOException("refused")
            selector.connectFailed(declared, InetSocketAddress("127.0.0.1", proxy.port), failure)
            assertTrue(failed.isEmpty())
            selector.connectFailed(undeclared, deviceProxy.address(), failure)
            assertEquals(listOf(deviceProxy.address()), failed.toList())

            // Stopped: everything is the platform's.
            endpoint = null
            assertEquals(listOf(deviceProxy), selector.select(declared))

            // No platform selector at all: direct.
            ProxySelector.setDefault(null)
            assertEquals(listOf(java.net.Proxy.NO_PROXY), selector.select(undeclared))
        } finally {
            ProxySelector.setDefault(before)
        }
    }

    @Test
    fun theClientFollowsTheDeclaredHostsOfALaterStart() {
        repeat(2) { backend.enqueue(MockResponse().setBody("hello")) }
        val client = client()
        declaredHosts = emptySet()
        assertEquals("hello", client.get(backend))
        assertTrue(proxy.requests.isEmpty())

        declaredHosts = setOf("localhost")
        client.connectionPool.evictAll()
        assertEquals("hello", client.get(backend))
        assertEquals(1, proxy.requests.size)
    }

    @Test
    fun anEarlierProxySettingIsReplaced() {
        backend.enqueue(MockResponse().setBody("hello"))
        val elsewhere = java.net.Proxy(java.net.Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", 9))
        assertEquals("hello", client { proxy(elsewhere) }.get(backend))
        assertEquals(1, proxy.requests.size)
    }

    @Test
    fun buildingAClientDoesNotTouchTheSdk() {
        client()
        assertEquals(0, endpointLookups)
    }

    @Test
    fun aHandshakeFailureIsReportedOnceAndNothingIsRetried() {
        val client = client { sslSocketFactory(distrusting.sslSocketFactory(), distrusting.trustManager) }
        assertThrows(SSLHandshakeException::class.java) { client.get(backend) }
        assertEquals(listOf("localhost"), reported.toList())
        assertEquals(1, proxy.requests.size)
        assertEquals(0, backend.requestCount)
    }

    @Test
    fun aBackendThatAbandonsTheHandshakeIsReportedOnceAndNothingIsRetried() {
        backend.enqueue(MockResponse().setSocketPolicy(SocketPolicy.FAIL_HANDSHAKE))
        assertThrows(SSLException::class.java) { client().get(backend) }
        assertEquals(listOf("localhost"), reported.toList())
        assertEquals(1, proxy.requests.size)
    }

    @Test
    fun aPinningFailureIsReported() {
        val pins = CertificatePinner.Builder().add("localhost", "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=").build()
        assertThrows(SSLPeerUnverifiedException::class.java) { client { certificatePinner(pins) }.get(backend) }
        assertEquals(listOf("localhost"), reported.toList())
        assertEquals(1, proxy.requests.size)
    }

    @Test
    fun aFailureOnAnEstablishedConnectionIsNotReportedAndTheRequestIsSentOnce() {
        backend.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST))
        assertThrows(IOException::class.java) { client().get(backend) }
        assertEquals(emptyList<String>(), reported.toList())
        assertEquals(1, backend.requestCount)
        assertEquals(1, proxy.requests.size)
    }

    @Test
    fun aTlsErrorOnAnEstablishedConnectionIsNotReported() {
        backend.enqueue(MockResponse().setBody("hello"))
        // Stands in for a TLS-level error while a response is read from a connection that had
        // completed its handshake, as a reused connection that was reset would produce.
        val failing = Interceptor { chain ->
            chain.proceed(chain.request()).close()
            throw SSLException("connection reset")
        }
        assertThrows(SSLException::class.java) { client { addNetworkInterceptor(failing) }.get(backend) }
        assertEquals(emptyList<String>(), reported.toList())
    }

    @Test
    fun aHandshakeFailureAtARedirectTargetIsReportedForThatHost() {
        // The first host answers and sends the client to a second one, where something else
        // answers in the backend's place.
        val elsewhere = MockWebServer()
        elsewhere.useHttps(
            HandshakeCertificates.Builder().heldCertificate(HeldCertificate.Builder().build()).build().sslSocketFactory(),
            false,
        )
        elsewhere.start()
        try {
            val target = "https://127.0.0.1:${elsewhere.port}/"
            backend.enqueue(MockResponse().setResponseCode(302).setHeader("Location", target))
            assertThrows(SSLHandshakeException::class.java) { client().get(backend) }
            assertEquals(listOf("127.0.0.1"), reported.toList())
            assertEquals(1, backend.requestCount)
            assertEquals(0, elsewhere.requestCount)
        } finally {
            elsewhere.shutdown()
        }
    }

    @Test
    fun aTlsErrorAfterARedirectOnAReusedConnectionIsNotReported() {
        backend.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "/next"))
        backend.enqueue(MockResponse().setBody("hello"))
        // Fails the second exchange, which runs on the connection the first one left open.
        val failing = Interceptor { chain ->
            val response = chain.proceed(chain.request())
            if (chain.request().url.encodedPath == "/next") {
                response.close()
                throw SSLException("connection reset")
            }
            response
        }
        assertThrows(SSLException::class.java) { client { addNetworkInterceptor(failing) }.get(backend) }
        assertEquals(emptyList<String>(), reported.toList())
        assertEquals(2, backend.requestCount)
        assertEquals(1, proxy.requests.size)
    }

    @Test
    fun aHandshakeFailureWhenTheClientReconnectsIsReported() {
        backend.enqueue(MockResponse().setBody("hello"))
        val client = client { protocols(http1) }
        assertEquals("hello", client.get(backend))

        // The connection the client kept turns out dead, the client opens another one itself
        // (its own retryOnConnectionFailure, which the helper leaves alone), and that one's
        // handshake fails.
        backend.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST))
        backend.enqueue(MockResponse().setSocketPolicy(SocketPolicy.FAIL_HANDSHAKE))
        assertThrows(SSLException::class.java) { client.get(backend) }
        assertEquals(listOf("localhost"), reported.toList())
        assertEquals(2, proxy.requests.size)
    }

    @Test
    fun aHandshakeFailureAfterAnAuthenticationChallengeIsReported() {
        // The backend asks for credentials and closes the connection; the client asks again on a
        // new one, and that one's handshake fails.
        backend.enqueue(
            MockResponse().setResponseCode(401)
                .setHeader("WWW-Authenticate", "Basic realm=\"backend\"")
                .setHeader("Connection", "close")
                .setSocketPolicy(SocketPolicy.DISCONNECT_AT_END),
        )
        backend.enqueue(MockResponse().setSocketPolicy(SocketPolicy.FAIL_HANDSHAKE))
        val client = client {
            protocols(http1)
            authenticator { _, response ->
                if (response.request.header("Authorization") != null) null
                else response.request.newBuilder().header("Authorization", "Basic dXNlcjpwYXNz").build()
            }
        }
        assertThrows(SSLException::class.java) { client.get(backend) }
        assertEquals(listOf("localhost"), reported.toList())
        assertEquals(2, proxy.requests.size)
    }

    @Test
    fun aHandshakeFailureAfterARequestTimeoutResponseIsReported() {
        // 408: the backend wants the request again, on another connection.
        backend.enqueue(
            MockResponse().setResponseCode(408)
                .setHeader("Connection", "close")
                .setSocketPolicy(SocketPolicy.DISCONNECT_AT_END),
        )
        backend.enqueue(MockResponse().setSocketPolicy(SocketPolicy.FAIL_HANDSHAKE))
        assertThrows(SSLException::class.java) { client { protocols(http1) }.get(backend) }
        assertEquals(listOf("localhost"), reported.toList())
        assertEquals(2, proxy.requests.size)
    }

    @Test
    fun anExchangeFailureThatEndsTheCallIsNotTakenForAHandshakeFailure() {
        // A TLS-level error on an established connection, seen below the helper's own
        // interceptor, with no reconnect after it.
        val failing = Interceptor { throw SSLException("connection reset") }
        val client = client().newBuilder().addNetworkInterceptor(failing).build()
        assertThrows(SSLException::class.java) { client.get(backend) }
        assertEquals(emptyList<String>(), reported.toList())
        assertEquals(1, proxy.requests.size)
    }

    @Test
    fun aTlsErrorInANetworkInterceptorAddedBeforeTheHelperIsNotReported() {
        // A body-logging interceptor, say, that meets a TLS error while it reads the response.
        // It was added before the helper and is still enclosed by the helper's own.
        backend.enqueue(MockResponse().setBody("hello"))
        val failing = Interceptor { chain ->
            chain.proceed(chain.request()).close()
            throw SSLException("connection reset")
        }
        val client = client { addNetworkInterceptor(failing) }
        assertEquals(2, client.networkInterceptors.size)
        assertTrue(client.networkInterceptors.last() === failing)
        assertThrows(SSLException::class.java) { client.get(backend) }
        assertEquals(emptyList<String>(), reported.toList())
    }

    @Test
    fun aFailureThatIsNotTlsIsNotReported() {
        val failing = Interceptor { throw IOException("the application's own interceptor failed") }
        assertThrows(IOException::class.java) { client { addInterceptor(failing) }.get(backend) }
        assertEquals(emptyList<String>(), reported.toList())
        assertTrue(proxy.requests.isEmpty())
    }

    @Test
    fun credentialsTheProxyRefusesAreNotOfferedAgain() {
        endpoint = OpenRungProxy("127.0.0.1", proxy.port, proxy.username, "wrong")
        assertThrows(IOException::class.java) { client().get(backend) }
        assertEquals(listOf(FakeProxy.Request(connectLine, authorized = false)), proxy.requests.toList())
        assertEquals(emptyList<String>(), reported.toList())
        assertEquals(0, backend.requestCount)
    }

    @Test
    fun credentialsAreGivenToTheSdkProxyAndToNoOther() {
        backend.enqueue(MockResponse().setBody("hello"))
        val client = client()
        client.get(backend) // the helper has now seen the SDK's proxy

        fun challengeFrom(proxy: java.net.Proxy): Request? {
            val address = Address(
                "localhost", 443, client.dns, client.socketFactory, client.sslSocketFactory, client.hostnameVerifier,
                client.certificatePinner, client.proxyAuthenticator, null, client.protocols, client.connectionSpecs,
                client.proxySelector,
            )
            val challenge = Response.Builder()
                .request(Request.Builder().url("https://localhost/").build())
                .protocol(Protocol.HTTP_1_1)
                .code(407)
                .message("Proxy Authentication Required")
                .build()
            return client.proxyAuthenticator.authenticate(Route(address, proxy, proxy.address() as InetSocketAddress), challenge)
        }

        val ours = java.net.Proxy(java.net.Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", proxy.port))
        val another = java.net.Proxy(java.net.Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", proxy.port + 1))
        assertTrue(challengeFrom(ours)!!.header("Proxy-Authorization")!!.startsWith("Basic "))
        assertNull(challengeFrom(another))
    }

    @Test
    fun theClientFollowsTheSdkBeingStartedAndStopped() {
        repeat(3) { backend.enqueue(MockResponse().setBody("hello")) }
        val client = client()

        endpoint = null // not started
        assertEquals("hello", client.get(backend))
        assertTrue(proxy.requests.isEmpty())

        endpoint = OpenRungProxy("127.0.0.1", proxy.port, proxy.username, proxy.password) // started
        client.connectionPool.evictAll()
        assertEquals("hello", client.get(backend))
        assertEquals(1, proxy.requests.size)

        endpoint = null // stopped
        client.connectionPool.evictAll()
        assertEquals("hello", client.get(backend))
        assertEquals(1, proxy.requests.size)
    }

    @Test
    fun withoutTheSdkTheClientConnectsDirectly() {
        endpoint = null
        backend.enqueue(MockResponse().setBody("hello"))
        val client = client()
        assertEquals("hello", client.get(backend))
        assertTrue(proxy.requests.isEmpty())

        // And a failure is not reported to an SDK that is not there.
        val failing = client.newBuilder().sslSocketFactory(distrusting.sslSocketFactory(), distrusting.trustManager).build()
        assertThrows(IOException::class.java) { failing.get(backend) }
        assertEquals(emptyList<String>(), reported.toList())
    }
}
