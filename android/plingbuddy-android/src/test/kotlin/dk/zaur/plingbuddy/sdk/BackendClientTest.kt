package dk.zaur.plingbuddy.sdk

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import java.io.IOException
import kotlin.test.assertEquals
import kotlin.test.assertIs

@OptIn(ExperimentalCoroutinesApi::class)
internal class BackendClientTest {
    private val request = HttpRequest("PUT", "https://example.com/sdk/v1/installations/id/", "{}")

    /** A transport that answers [statuses] in order (null for a network error), then 204. */
    private class ScriptedTransport(vararg statuses: Int?) : HttpTransport {
        private val remaining = ArrayDeque(statuses.toList())
        var requests = 0

        override suspend fun execute(request: HttpRequest): HttpResponse {
            requests++
            if (remaining.isEmpty()) return HttpResponse(204, "")
            val status = remaining.removeFirst() ?: throw IOException("unreachable")
            return HttpResponse(status, "", if (status == 429) mapOf("retry-after" to "30") else emptyMap())
        }
    }

    private fun TestScope.client(transport: HttpTransport) = BackendClient(transport, { currentTime })

    @Test
    fun aTransientFailureIsRetriedInTheCall() = runTest {
        for (status in listOf(null, 502, 503, 504)) {
            val transport = ScriptedTransport(status)

            val result = client(transport).send(request, Budget.REGISTRATION)

            assertEquals(204, assertIs<BackendResult.Answered>(result).response.status, "after $status")
            assertEquals(2, transport.requests, "after $status")
        }
    }

    @Test
    fun anAnswerThatWouldBeTheSameAgainIsNotRetried() = runTest {
        for (status in listOf(400, 404, 409, 500)) {
            val transport = ScriptedTransport(status)

            val result = client(transport).send(request, Budget.REGISTRATION)

            assertEquals(status, assertIs<BackendResult.Answered>(result).response.status)
            assertEquals(1, transport.requests, "after $status")
        }
    }

    @Test
    fun aRateLimitPausesOnlyItsOwnBudget() = runTest {
        val transport = ScriptedTransport(429)
        val client = client(transport)

        assertEquals(30_000, assertIs<BackendResult.RateLimited>(client.send(request, Budget.REGISTRATION)).waitMillis)
        advanceTimeBy(29_500)

        val paused = assertIs<BackendResult.RateLimited>(client.send(request, Budget.REGISTRATION))
        assertEquals(1_000, paused.waitMillis, "a paused request waits at least a second")
        assertIs<BackendResult.Answered>(client.send(request, Budget.EVENTS))
        assertEquals(2, transport.requests, "the paused request wasn't sent")
    }

    @Test
    fun aShorterWaitNeverCutsALongerOneShort() = runTest {
        val inFlight = CompletableDeferred<Unit>()
        var sent = 0
        val transport = HttpTransport {
            sent++
            if (sent == 1) {
                inFlight.await()
                HttpResponse(429, "", mapOf("retry-after" to "5"))
            } else {
                HttpResponse(429, "", mapOf("retry-after" to "60"))
            }
        }
        val client = client(transport)
        val slow = async { client.send(request, Budget.EVENTS) }
        runCurrent()
        client.send(request, Budget.EVENTS)

        inFlight.complete(Unit)
        slow.await()
        advanceTimeBy(10_000)

        assertIs<BackendResult.RateLimited>(client.send(request, Budget.EVENTS))
        assertEquals(2, sent, "the 60 s pause still holds after the in-flight request's 5 s")
    }

    @Test
    fun aTransportErrorOtherThanTheNetworkIsUnreachableAndCarriesNoValue() = runTest {
        // The platform refuses a header value with a newline, naming the value in its message.
        val transport = HttpTransport { throw IllegalArgumentException("Unexpected char in header value: secret-token") }

        val result = client(transport).send(request, Budget.REGISTRATION)

        assertEquals("IllegalArgumentException", assertIs<BackendResult.Unreachable>(result).reason)
    }

    @Test
    fun anOverflowingRetryAfterIsReadAsAnHourOrTheDefault() {
        assertEquals(3_600_000, BackendClient.retryAfterMillis("9223372036854775807"))
        assertEquals(60_000, BackendClient.retryAfterMillis("99999999999999999999"))
        assertEquals(7_000, BackendClient.retryAfterMillis(" 7 "))
    }
}
