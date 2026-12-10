// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Proxy
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.Credentials
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.openrung.sdk.internal.InstallationKey
import org.openrung.sdk.internal.NetworkObservation
import org.openrung.sdk.internal.NetworkObserver

/**
 * What only a device can show: the real Go core loaded from the AAR, the Android Keystore, and
 * the system's network callbacks. Nothing here leaves the device: the backend is on the
 * device's own loopback, and in "auto" no broker is contacted until a declared host needs a
 * relay, which never happens here.
 */
@RunWith(AndroidJUnit4::class)
class OnDeviceTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val certificate = HeldCertificate.Builder().addSubjectAlternativeName("localhost").build()
    private val backend = MockWebServer()
    private val trusting = HandshakeCertificates.Builder().addTrustedCertificate(certificate.certificate).build()

    @Before
    fun startBackend() {
        backend.useHttps(HandshakeCertificates.Builder().heldCertificate(certificate).build().sslSocketFactory(), false)
        backend.start()
    }

    @After
    fun stop() {
        OpenRung.stop()
        backend.shutdown()
    }

    private fun awaitState(wanted: OpenRungState) = runBlocking {
        withTimeout(10_000) { OpenRung.state.first { it == wanted } }
    }

    private fun client(configure: OkHttpClient.Builder.() -> Unit = { openRung() }): OkHttpClient =
        OkHttpClient.Builder()
            .sslSocketFactory(trusting.sslSocketFactory(), trusting.trustManager)
            .readTimeout(10, TimeUnit.SECONDS)
            .apply(configure)
            .build()

    private fun OkHttpClient.get(): String =
        newCall(Request.Builder().url(backend.url("/")).build()).execute().use { it.body!!.string() }

    @Test
    fun theCoreLoadsAndItsProxyCarriesARequestBeforeStart() {
        val proxy = OpenRung.proxy!!
        assertEquals("127.0.0.1", proxy.host)
        assertTrue(proxy.port in 1..65535)
        assertEquals(OpenRungState.IDLE, OpenRung.state.value)

        // The endpoint itself, the way another HTTP stack would use it.
        val address = Proxy(Proxy.Type.HTTP, InetSocketAddress(proxy.host, proxy.port))
        val viaProxy = client {
            proxy(address)
            proxyAuthenticator { _, response ->
                response.request.newBuilder()
                    .header("Proxy-Authorization", Credentials.basic(proxy.username, proxy.password))
                    .build()
            }
        }
        backend.enqueue(MockResponse().setBody("hello"))
        assertEquals("hello", viaProxy.get())
    }

    @Test
    fun theHelperLeavesAClientAloneUntilTheSdkIsStarted() {
        val client = client()
        backend.enqueue(MockResponse().setBody("direct"))
        assertEquals("direct", client.get())
        assertEquals(listOf(Proxy.NO_PROXY), client.proxySelector.select(backend.url("/").toUri()))

        assertTrue(OpenRung.start(context, OpenRungConfig(hosts = listOf("api.example.org"))))
        assertEquals(Proxy.Type.HTTP, client.proxySelector.select(backend.url("/").toUri()).single().type())
        OpenRung.stop()
        assertEquals(listOf(Proxy.NO_PROXY), client.proxySelector.select(backend.url("/").toUri()))
    }

    @Test
    fun startedInAutoARequestGoesDirectAndTheStateSaysSo() {
        assertTrue(OpenRung.start(context, OpenRungConfig(hosts = listOf("api.example.org", "*.cdn.example.org"))))
        awaitState(OpenRungState.DIRECT)

        // Through the helper, and so through the SDK's proxy: the backend is not a declared
        // host, so the proxy takes it there directly.
        val client = client()
        assertEquals(Proxy.Type.HTTP, client.proxySelector.select(backend.url("/").toUri()).single().type())
        backend.enqueue(MockResponse().setBody("hello"))
        assertEquals("hello", client.get())
        assertEquals(OpenRungState.DIRECT, OpenRung.state.value)

        OpenRung.stop()
        awaitState(OpenRungState.IDLE)
    }

    @Test
    fun theProxyRefusesAClientWithoutThisProcessCredentials() {
        val proxy = OpenRung.proxy!!
        val address = Proxy(Proxy.Type.HTTP, InetSocketAddress(proxy.host, proxy.port))
        backend.enqueue(MockResponse().setBody("hello"))
        // The same proxy, without the helper's authenticator.
        val failure = assertThrows(IOException::class.java) { client { proxy(address) }.get() }
        assertTrue(failure.message, failure.message!!.contains("407") || failure.message!!.contains("authenticate"))
        assertEquals(0, backend.requestCount)
    }

    @Test
    fun aRefusedConfigurationThrowsAndOffNeedsNoHosts() {
        assertThrows(IllegalArgumentException::class.java) { OpenRung.start(context, OpenRungConfig(hosts = emptyList())) }
        assertThrows(IllegalArgumentException::class.java) { OpenRung.start(context, OpenRungConfig(hosts = listOf("192.0.2.1"))) }
        assertThrows(IllegalArgumentException::class.java) { OpenRung.start(context, OpenRungConfig(hosts = listOf("*.org"))) }
        assertEquals(OpenRungState.IDLE, OpenRung.state.value)

        assertTrue(OpenRung.start(context, OpenRungConfig(hosts = emptyList(), mode = OpenRungMode.OFF)))
        awaitState(OpenRungState.DIRECT)
    }

    @Test
    fun theKeystoreKeyIsStableAndItsSignaturesVerify() {
        val key = InstallationKey.androidKeystore()
        val encoded = key.publicKey()
        assertEquals(91, encoded.size)
        // A second handle on the Keystore finds the same key instead of making another.
        assertArrayEquals(encoded, InstallationKey.androidKeystore().publicKey())

        val public = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(encoded))
        val digest = MessageDigest.getInstance("SHA-256").digest("challenge".toByteArray())
        val raw = key.sign(digest)
        assertEquals(64, raw.size)
        val verifier = Signature.getInstance("NONEwithECDSA").apply {
            initVerify(public)
            update(digest)
        }
        assertTrue(verifier.verify(der(raw)))
    }

    @Test
    fun theNetworkObserverDeliversTheCurrentNetworkBeforeItReturns() {
        val seen = mutableListOf<NetworkObservation>()
        NetworkObserver(context, warn = { message, _ -> throw AssertionError(message) }) { seen += it }.use {
            assertEquals(1, seen.size)
            assertTrue("the test device is online", seen.single().up)
            assertTrue(seen.single().fingerprint.isNotEmpty())
        }
    }

    private fun der(raw: ByteArray): ByteArray {
        fun integer(half: ByteArray): ByteArray {
            val value = java.math.BigInteger(1, half).toByteArray()
            return byteArrayOf(0x02, value.size.toByte()) + value
        }
        val body = integer(raw.copyOfRange(0, 32)) + integer(raw.copyOfRange(32, 64))
        return byteArrayOf(0x30, body.size.toByte()) + body
    }
}
