// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk

import java.io.Closeable
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread

/**
 * A stand-in for the SDK's loopback proxy: HTTP CONNECT with Basic credentials, and nothing else.
 * It records what each client asked for, which is how the tests see what OkHttp really sent.
 */
internal class FakeProxy(val username: String = "user", val password: String = "secret") : Closeable {
    /** One request the proxy received. */
    data class Request(val line: String, val authorized: Boolean)

    private val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    private val sockets = CopyOnWriteArrayList<Socket>()
    val requests = CopyOnWriteArrayList<Request>()
    val port: Int get() = server.localPort

    init {
        thread(isDaemon = true, name = "fake-proxy") {
            while (true) {
                val client = try {
                    server.accept()
                } catch (_: Exception) {
                    return@thread
                }
                sockets += client
                thread(isDaemon = true) { runCatching { serve(client) }; runCatching { client.close() } }
            }
        }
    }

    private fun serve(client: Socket) {
        val head = readHead(client.getInputStream()) ?: return
        val lines = head.split("\r\n")
        val expected = "Basic " + Base64.getEncoder().encodeToString("$username:$password".toByteArray())
        val authorized = lines.any { it.equals("Proxy-Authorization: $expected", ignoreCase = true) }
        requests += Request(lines.first(), authorized)

        val parts = lines.first().split(" ")
        val out = client.getOutputStream()
        if (parts.size != 3 || parts[0] != "CONNECT") {
            out.write("HTTP/1.1 405 Method Not Allowed\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".toByteArray())
            return
        }
        if (!authorized) {
            out.write(
                ("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"openrung\"\r\n" +
                    "Connection: close\r\nContent-Length: 0\r\n\r\n").toByteArray(),
            )
            return
        }
        val (host, port) = parts[1].split(":")
        Socket(host, port.toInt()).use { backend ->
            sockets += backend
            out.write("HTTP/1.1 200 Connection established\r\n\r\n".toByteArray())
            out.flush()
            val upstream = thread(isDaemon = true) {
                runCatching { client.getInputStream().copyTo(backend.getOutputStream()) }
                runCatching { backend.shutdownOutput() }
            }
            runCatching { backend.getInputStream().copyTo(out) }
            runCatching { client.shutdownOutput() }
            upstream.join(2_000)
        }
    }

    private fun readHead(input: InputStream): String? {
        val head = StringBuilder()
        while (!head.endsWith("\r\n\r\n")) {
            val byte = input.read()
            if (byte < 0) return null
            head.append(byte.toChar())
        }
        return head.toString().removeSuffix("\r\n\r\n")
    }

    override fun close() {
        runCatching { server.close() }
        sockets.forEach { runCatching { it.close() } }
    }
}
