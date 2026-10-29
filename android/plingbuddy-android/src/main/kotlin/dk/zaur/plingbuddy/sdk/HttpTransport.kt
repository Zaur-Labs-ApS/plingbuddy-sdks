package dk.zaur.plingbuddy.sdk

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/** One HTTP request to the backend. The body is JSON text. */
internal class HttpRequest(
    val method: String,
    val url: String,
    val body: String,
    val headers: Map<String, String> = emptyMap(),
)

/** The backend's answer. Header names are lower-case. */
internal class HttpResponse(
    val status: Int,
    val body: String,
    val headers: Map<String, String> = emptyMap(),
)

/** Sends one request; tests replace the network. */
internal fun interface HttpTransport {
    /**
     * Sends [request] and answers the response, whatever its status.
     *
     * @throws IOException when the backend can't be reached.
     */
    suspend fun execute(request: HttpRequest): HttpResponse
}

/**
 * Sends with `HttpURLConnection` on the IO dispatcher. It follows the app's
 * network security config, and never follows redirects, so the installation
 * secret and identity tokens only ever go to the configured host.
 */
internal class UrlConnectionTransport(private val timeoutMillis: Int) : HttpTransport {
    override suspend fun execute(request: HttpRequest): HttpResponse = withContext(Dispatchers.IO) {
        val connection = URL(request.url).openConnection() as HttpURLConnection
        // Interrupting the thread doesn't end a blocked socket read, so a timeout would wait for it; closing the
        // connection does end it, so cancellation closes it.
        // Undispatched, so it reaches its finally even when cancelled before an IO thread is free.
        val closeOnCancel = launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                awaitCancellation()
            } finally {
                connection.disconnect()
            }
        }
        try {
            runInterruptible { exchange(connection, request) }
        } catch (error: IOException) {
            // The connection closed by a cancellation ends the request as cancelled, not as a network error.
            ensureActive()
            throw error
        } finally {
            closeOnCancel.cancel()
        }
    }

    private fun exchange(connection: HttpURLConnection, request: HttpRequest): HttpResponse = try {
        connection.requestMethod = request.method
        connection.connectTimeout = timeoutMillis
        connection.readTimeout = timeoutMillis
        connection.instanceFollowRedirects = false
        connection.doOutput = true
        connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
        connection.setRequestProperty("Accept", "application/json")
        for ((name, value) in request.headers) connection.setRequestProperty(name, value)
        connection.outputStream.use { it.write(request.body.toByteArray(Charsets.UTF_8)) }
        val status = connection.responseCode
        val stream = if (status >= 400) connection.errorStream else connection.inputStream
        val body = stream?.use { it.readBytes().toString(Charsets.UTF_8) } ?: ""
        val headers = connection.headerFields.orEmpty()
            .filterKeys { it != null }
            .mapKeys { it.key.lowercase() }
            .mapValues { it.value.firstOrNull().orEmpty() }
        HttpResponse(status, body, headers)
    } finally {
        connection.disconnect()
    }
}
