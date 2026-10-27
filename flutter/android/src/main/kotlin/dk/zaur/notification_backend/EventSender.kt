package dk.zaur.notification_backend

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** What became of a batch of events sent to the backend. */
internal enum class SendOutcome {
    /** Stored (200, 201 or 204): drop the batch. */
    SENT,

    /** Refused with a 400, which sending it again would get too: drop the batch. */
    REJECTED,

    /** Not stored, e.g. offline, a timeout or a 5xx: keep the batch for later. */
    KEPT,
}

/** Sends one HTTP request; tests replace the network. */
internal fun interface EventTransport {
    /**
     * POSTs [body] as JSON to [url] and returns the response's status code.
     * Blocks, so don't call it on the main thread.
     *
     * @throws IOException if the backend couldn't be reached or didn't answer in time.
     */
    fun post(url: URL, body: String): Int
}

/**
 * Sends a batch of events to the backend once, without retrying: only Dart
 * retries, from what's left in the [EventQueue].
 */
internal class EventSender(private val transport: EventTransport = HttpEventTransport()) {
    /**
     * Sends [events] for [endpoint] under the application and subscription in
     * [state]. Blocks, so don't call it on the main thread.
     */
    fun send(state: SharedState, endpoint: EventEndpoint, events: List<JSONObject>): SendOutcome {
        val body = JSONObject()
            .put("application_id", state.applicationId)
            .put("subscription_id", state.subscriptionId)
            .put("events", JSONArray(events))
        val status = try {
            transport.post(URL(URL(state.baseUrl), "sdk/v1/events/${endpoint.wireName}/"), body.toString())
        } catch (error: IOException) {
            // Info, not a warning: offline is normal. The reason shows what
            // else went wrong, e.g. a plain http backend the app's network
            // security config refuses.
            Log.i(TAG, "Could not send events, keeping them for later: $error")
            return SendOutcome.KEPT
        } catch (error: RuntimeException) {
            // E.g. a base URL that isn't http(s), which HttpURLConnection can't
            // open. Callers run in the app's background process, where an
            // uncaught exception would end it.
            Log.w(TAG, "Could not send events", error)
            return SendOutcome.KEPT
        }
        return when (status) {
            // The same successes Dart accepts, so both senders treat an answer alike.
            200, 201, 204 -> SendOutcome.SENT
            400 -> SendOutcome.REJECTED
            else -> SendOutcome.KEPT
        }
    }

    private companion object {
        const val TAG = "notification_backend"
    }
}

/**
 * Sends with `HttpURLConnection`, which follows the app's network security
 * config: a plain `http` backend needs cleartext traffic allowed.
 */
internal class HttpEventTransport(private val timeoutMillis: Int = DEFAULT_TIMEOUT_MILLIS) : EventTransport {
    override fun post(url: URL, body: String): Int {
        val connection = url.openConnection() as HttpURLConnection
        try {
            connection.requestMethod = "POST"
            connection.connectTimeout = timeoutMillis
            connection.readTimeout = timeoutMillis
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            connection.setRequestProperty("Accept", "application/json")
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            return connection.responseCode
        } finally {
            connection.disconnect()
        }
    }

    private companion object {
        val DEFAULT_TIMEOUT_MILLIS = TimeUnit.SECONDS.toMillis(10).toInt()
    }
}

/**
 * Reports events the native side sees, such as a push being received, while
 * the app may not be running: the entry point for the hooks.
 *
 * Each event is queued first, so it survives the process being killed, then
 * sent once right away, alone or with the events of the same [EventBatch]. It's
 * removed from the queue if the backend stored or refused it; otherwise it
 * waits for Dart, which sends what's left on the next launch or resume.
 */
internal class EventReporter(
    private val queue: EventQueue,
    private val sharedStateStore: SharedStateStore,
    private val sender: EventSender = EventSender(),
) {
    /** Creates a reporter on [context]'s queue and shared state. */
    constructor(context: Context) : this(EventQueue(context), SharedStateStore(context))

    /**
     * Queues [event] for [endpoint], stamped with the shared subscription, and
     * sends it once. Without a shared subscription it only queues it. Blocks
     * while sending, so don't call it on the main thread.
     */
    fun report(endpoint: EventEndpoint, event: JSONObject) {
        startBatch(endpoint).apply { add(event) }.send()
    }

    /**
     * [report]s [event] on [executor] instead of the calling thread, then
     * calls [done], also if reporting failed. An unexpected error is logged
     * rather than thrown on that thread, where it would end the app.
     */
    fun reportInBackground(
        endpoint: EventEndpoint,
        event: JSONObject,
        executor: Executor = nativeReportExecutor,
        done: () -> Unit = {},
    ) {
        executor.execute {
            try {
                report(endpoint, event)
            } catch (error: RuntimeException) {
                Log.w(TAG, "Could not report an event", error)
            } finally {
                done()
            }
        }
    }

    /**
     * Starts a batch of events for [endpoint] that [EventBatch.send] sends in
     * one request, under the shared subscription as it is now.
     */
    fun startBatch(endpoint: EventEndpoint): EventBatch = EventBatch(endpoint, sharedStateStore.read())

    /**
     * Events that are queued one by one as they happen and sent together.
     * Meant for one thread: it isn't synchronized.
     */
    inner class EventBatch internal constructor(
        private val endpoint: EventEndpoint,
        private val state: SharedState?,
    ) {
        private val events = mutableListOf<JSONObject>()
        private val names = mutableListOf<String>()

        /**
         * Queues [event] right away, stamped with the batch's subscription, so
         * it survives the process being killed before [send].
         */
        fun add(event: JSONObject) {
            events.add(event)
            queue.add(endpoint, state?.subscriptionId, event)?.let(names::add)
        }

        /**
         * Sends the added events once and removes them from the queue if the
         * backend stored or refused them. Without a shared subscription it
         * sends nothing, and Dart sends them later. Blocks while sending, so
         * don't call it on the main thread.
         */
        fun send() {
            if (state == null || events.isEmpty()) return
            // Sent even if some couldn't be queued: one try is better than none.
            val outcome = sender.send(state, endpoint, events)
            if (outcome != SendOutcome.KEPT && names.isNotEmpty()) queue.remove(names)
        }

        /**
         * [send]s on [executor] instead of the calling thread. Add nothing
         * after calling it. An unexpected error is logged rather than thrown
         * on that thread, where it would end the app.
         */
        fun sendInBackground(executor: Executor = nativeReportExecutor) {
            executor.execute {
                try {
                    send()
                } catch (error: RuntimeException) {
                    Log.w(TAG, "Could not send events", error)
                }
            }
        }
    }

    private companion object {
        const val TAG = "notification_backend"
    }
}

/**
 * One thread for the whole process on which native hooks report events when
 * they can't block their own thread, such as the main thread. Separate from the
 * plugin's event queue thread, so a slow backend never holds up Dart's queue
 * calls, and one thread, so reports don't pile up connections.
 */
internal val nativeReportExecutor: Executor by lazy {
    Executors.newSingleThreadExecutor { task -> Thread(task, "notification_backend_reports").apply { isDaemon = true } }
}

/**
 * Formats [millis] as the backend's `occurred_at`: ISO 8601 with
 * milliseconds and the offset of [timeZone], e.g.
 * `2026-10-07T11:30:00.123+02:00`.
 */
internal fun occurredAt(millis: Long, timeZone: TimeZone = TimeZone.getDefault()): String {
    // SimpleDateFormat rather than java.time, which needs API 26.
    val format = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSXXX", Locale.ROOT)
    format.timeZone = timeZone
    return format.format(Date(millis))
}
