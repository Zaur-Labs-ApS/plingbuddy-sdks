package dk.zaur.plingbuddy.sdk

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException

/** The backend's two rate-limit budgets: a 429 pauses only its own. */
internal enum class Budget { REGISTRATION, EVENTS }

/** What became of a request. */
internal sealed interface BackendResult {
    /** The backend answered with a status other than 429. */
    class Answered(val response: HttpResponse) : BackendResult

    /** The backend couldn't be reached, or didn't answer in time, also after the in-call retries. */
    class Unreachable(val reason: String) : BackendResult

    /** Rate limited: by a 429 now, or by an earlier one whose wait isn't over, in which case nothing was sent. */
    class RateLimited(val waitMillis: Long) : BackendResult
}

/**
 * Sends requests to the backend with a timeout per attempt and in-call
 * retries, and keeps the rate-limit pauses. Every request the SDK makes is
 * idempotent, so a request that may have reached the backend can be sent again.
 *
 * @param clock The current time in milliseconds since the epoch.
 * @param retryDelays How long to wait before each retry.
 */
internal class BackendClient(
    private val transport: HttpTransport,
    private val clock: () -> Long,
    private val timeoutMillis: Long = DEFAULT_TIMEOUT_MILLIS,
    private val retryDelays: List<Long> = DEFAULT_RETRY_DELAYS,
) {
    private val pausedUntil = HashMap<Budget, Long>()

    /**
     * Sends [request] under [budget]. A network error, a timeout, a 502, 503
     * or 504 is retried after each of [retryDelays]. A 429 is never retried in
     * the call: it pauses the budget for its `Retry-After`, and while a budget
     * is paused its requests aren't sent. A pause ends at its deadline.
     */
    suspend fun send(request: HttpRequest, budget: Budget): BackendResult {
        remainingPause(budget)?.let { return BackendResult.RateLimited(it) }
        var attempt = 0
        while (true) {
            val response = try {
                withTimeoutOrNull(timeoutMillis) { transport.execute(request) }
            } catch (error: CancellationException) {
                throw error
            } catch (error: IOException) {
                null
            } catch (error: RuntimeException) {
                // For example a header value the platform refuses. Its message can hold the value, so only the type is kept.
                return BackendResult.Unreachable(error.javaClass.simpleName)
            }
            val retryable = response == null || response.status in RETRIED_STATUSES
            if (retryable && attempt < retryDelays.size) {
                delay(retryDelays[attempt])
                attempt++
                continue
            }
            if (response == null) return BackendResult.Unreachable("no answer")
            if (response.status == 429) {
                val wait = retryAfterMillis(response.headers["retry-after"])
                pause(budget, clock() + wait)
                return BackendResult.RateLimited(wait)
            }
            return BackendResult.Answered(response)
        }
    }

    private fun remainingPause(budget: Budget): Long? = synchronized(pausedUntil) {
        val until = pausedUntil[budget] ?: return null
        val remaining = until - clock()
        // The pause is over at its deadline; a paused request waits at least a second.
        if (remaining <= 0) null else maxOf(remaining, MINIMUM_WAIT_MILLIS)
    }

    /** Pauses [budget] until [until], unless it's paused longer already: a shorter wait never cuts a longer one short. */
    private fun pause(budget: Budget, until: Long) = synchronized(pausedUntil) {
        pausedUntil[budget] = maxOf(pausedUntil[budget] ?: 0, until)
    }

    companion object {
        const val DEFAULT_TIMEOUT_MILLIS = 20_000L
        val DEFAULT_RETRY_DELAYS = listOf(500L, 2_000L)
        private val RETRIED_STATUSES = setOf(502, 503, 504)
        private const val MINIMUM_WAIT_MILLIS = 1_000L
        private const val MAXIMUM_WAIT_MILLIS = 3_600_000L
        private const val DEFAULT_WAIT_MILLIS = 60_000L
        private val WHOLE_SECONDS = Regex("""\s*\d+\s*""")

        /**
         * Reads `Retry-After` as whole seconds. A missing or unreadable value
         * (an HTTP date, a fraction, a negative or an overflowing number)
         * means 60 s; the wait is kept within 1 s and 1 hour.
         */
        fun retryAfterMillis(header: String?): Long {
            if (header == null || !WHOLE_SECONDS.matches(header)) return DEFAULT_WAIT_MILLIS
            val seconds = header.trim().toLongOrNull() ?: return DEFAULT_WAIT_MILLIS
            val millis = if (seconds > MAXIMUM_WAIT_MILLIS / 1000) MAXIMUM_WAIT_MILLIS else seconds * 1000
            return millis.coerceIn(MINIMUM_WAIT_MILLIS, MAXIMUM_WAIT_MILLIS)
        }
    }
}
