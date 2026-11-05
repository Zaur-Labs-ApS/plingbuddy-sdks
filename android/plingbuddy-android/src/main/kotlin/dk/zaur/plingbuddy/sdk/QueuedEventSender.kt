package dk.zaur.plingbuddy.sdk

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/**
 * Sends what waits in the [EventQueue], retrying across rounds; the one-shot
 * reporters only try once. One round runs at a time, and asking for a round
 * while one runs gives exactly one more round after it.
 */
internal class QueuedEventSender(
    private val store: StateStore,
    private val queue: EventQueue,
    private val client: BackendClient,
    private val scope: CoroutineScope,
    private val reporter: ErrorReporter,
) {
    private val lock = Any()
    private var running = false
    private var again = false
    private var rounds: Job? = null
    private var retryJob: Job? = null

    fun requestRound() {
        synchronized(lock) {
            if (running) {
                again = true
                return
            }
            running = true
            // Set under the lock, so a caller of awaitRunningRounds that sees running also sees this job.
            rounds = scope.launch {
                try {
                    while (true) {
                        round()
                        synchronized(lock) {
                            if (!again) return@launch
                            again = false
                        }
                    }
                } finally {
                    synchronized(lock) { running = false }
                }
            }
        }
    }

    /**
     * Waits until the rounds running now are done, so their requests got an
     * answer. A round that starts while a deletion is pending sends nothing,
     * so the recipient's delete can follow.
     */
    suspend fun awaitRunningRounds() {
        synchronized(lock) { if (running) rounds else null }?.join()
    }

    /**
     * Sends every queued event of the accepted installation, per endpoint,
     * notifications first, in batches of at most 100. Without an accepted
     * installation the events wait. Events stamped with another installation
     * are removed unsent.
     */
    private suspend fun round() {
        val credentials = store.read { EventCredentials.from(it) } ?: return
        if (credentials.deletionPending) return
        val pending = queue.pending()
        val (current, stale) = pending.partition { it.installationId == null || it.installationId == credentials.installationId }
        if (stale.isNotEmpty()) queue.remove(stale.map { it.name })
        for (endpoint in listOf(EventEndpoint.NOTIFICATIONS, EventEndpoint.DEVICES)) {
            for (batch in current.filter { it.endpoint == endpoint }.chunked(BATCH_SIZE)) {
                if (!send(credentials, endpoint, batch)) break
            }
        }
    }

    /** Sends one batch; answers whether the endpoint may go on. */
    private suspend fun send(credentials: EventCredentials, endpoint: EventEndpoint, batch: List<QueuedEvent>): Boolean {
        val body = JSONObject()
            .put("application_id", credentials.applicationId)
            .put("installation_id", credentials.installationId)
            .put("installation_secret", credentials.installationSecret)
            .put("events", JSONArray(batch.map { it.event }))
        val request = HttpRequest("POST", credentials.baseUrl + "sdk/v1/events/${endpoint.wireName}/", body.toString())
        return when (val result = client.send(request, Budget.EVENTS)) {
            is BackendResult.Answered -> {
                val status = result.response.status
                // A 400 is a batch the backend will never take, so it's dropped like a stored one.
                if (status in 200..299 || status == 400) {
                    queue.remove(batch.map { it.name })
                    true
                } else {
                    if (status >= 500) reporter.report(ErrorCode.SERVER_ERROR, "The service couldn't take the events; they're kept")
                    false
                }
            }
            is BackendResult.Unreachable -> {
                reporter.report(ErrorCode.UNREACHABLE, "The service couldn't be reached; the events are kept")
                false
            }
            is BackendResult.RateLimited -> {
                reporter.report(ErrorCode.RATE_LIMITED, "The service rate limited the events; they're kept")
                retryAfter(result.waitMillis)
                false
            }
        }
    }

    /** One timer: a newer wait replaces it. */
    private fun retryAfter(waitMillis: Long) {
        synchronized(lock) {
            retryJob?.cancel()
            retryJob = scope.launch {
                delay(waitMillis)
                requestRound()
            }
        }
    }

    private companion object {
        const val BATCH_SIZE = 100
    }
}
