package dk.zaur.notification_backend

import org.json.JSONObject
import java.io.IOException
import java.net.URL

/** Answers every request with [status], or throws [error], and records what was sent. */
internal class FakeTransport(var status: Int = 204, var error: IOException? = null) : EventTransport {
    val requests = mutableListOf<Pair<URL, JSONObject>>()

    /** The `event_type` of every event sent, request by request. */
    val eventTypes: List<List<String>>
        get() = requests.map { (_, body) ->
            val events = body.getJSONArray("events")
            (0 until events.length()).map { events.getJSONObject(it).getString("event_type") }
        }

    override fun post(url: URL, body: String): Int {
        requests.add(url to JSONObject(body))
        error?.let { throw it }
        return status
    }
}
