package dk.zaur.plingbuddy.sdk

import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Before
import org.junit.Test
import java.io.BufferedReader
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketException
import java.net.URL
import java.util.Collections
import kotlin.concurrent.thread
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

// A real local server, because the rule lives in HttpURLConnection's settings.
internal class HttpTransportTest {
    private lateinit var server: ServerSocket
    private val paths: MutableList<String> = Collections.synchronizedList(mutableListOf())
    private val baseUrl get() = "http://127.0.0.1:${server.localPort}"

    /** Redirects every request under /sdk/ to /elsewhere/ on the same server, and answers 204 there. */
    @Before
    fun startServer() {
        server = ServerSocket(0, 50, InetAddress.getLoopbackAddress())
        thread(isDaemon = true) {
            try {
                while (true) server.accept().use { socket -> answer(socket.getInputStream().bufferedReader(), socket.getOutputStream()) }
            } catch (closed: SocketException) {
                // stopServer closed the socket.
            }
        }
    }

    private fun answer(reader: BufferedReader, output: OutputStream) {
        val path = reader.readLine().split(" ")[1]
        var contentLength = 0
        while (true) {
            val header = reader.readLine()
            if (header.isNullOrEmpty()) break
            if (header.startsWith("Content-Length:", ignoreCase = true)) contentLength = header.substringAfter(":").trim().toInt()
        }
        repeat(contentLength) { reader.read() }
        paths += path
        val response = if (path.startsWith("/sdk/")) {
            "HTTP/1.1 302 Found\r\nLocation: $baseUrl/elsewhere/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        } else {
            "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"
        }
        output.write(response.toByteArray())
        output.flush()
    }

    @After
    fun stopServer() = server.close()

    @Test
    fun neitherTransportFollowsARedirect_soTheSecretOnlyGoesToTheConfiguredUrl() = runBlocking {
        val put = UrlConnectionTransport(5_000).execute(HttpRequest("PUT", "$baseUrl/sdk/v1/installations/id/", """{"installation_secret": "secret"}"""))
        val events = HttpEventTransport(5_000).post(URL("$baseUrl/sdk/v1/events/devices/"), """{"installation_secret": "secret"}""")

        assertEquals(302, put.status, "the redirect comes back as the answer, which the sync refuses")
        assertEquals(302, events)
        assertEquals(listOf("/sdk/v1/installations/id/", "/sdk/v1/events/devices/"), paths.toList())
    }

    @Test
    fun anAttemptEndsAtItsTimeoutEvenWhenTheServiceNeverAnswers() = runBlocking {
        // Never accepted, but the system completes the connection, so the request waits for an answer that never comes.
        ServerSocket(0, 50, InetAddress.getLoopbackAddress()).use { silent ->
            val started = System.nanoTime()
            val response = withTimeoutOrNull(200) {
                UrlConnectionTransport(60_000).execute(HttpRequest("PUT", "http://127.0.0.1:${silent.localPort}/sdk/v1/installations/id/", "{}"))
            }
            val elapsedMillis = (System.nanoTime() - started) / 1_000_000

            assertNull(response)
            assertTrue(elapsedMillis < 5_000, "the request ended after $elapsedMillis ms, not at the timeout")
        }
    }
}
