package dk.zaur.plingbuddy.sdk.conformance

import dk.zaur.plingbuddy.sdk.HttpRequest
import dk.zaur.plingbuddy.sdk.HttpResponse
import dk.zaur.plingbuddy.sdk.HttpTransport
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.awaitCancellation
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.URL

/**
 * The backend the conformance scenarios script: a model of the installations
 * API and the events endpoints, with scripted answers used first
 * (`spec/conformance/README.md`, *given.backend*).
 */
internal class FakeBackend : HttpTransport {
    /** A request the SDK sent; [kind] is `put`, `delete`, `notifications` or `devices`. */
    class Recorded(val url: String, val body: JSONObject, val headers: Map<String, String>) {
        val path: String = URL(url).path
        val kind: String = when {
            path.endsWith("/delete-recipient/") -> "delete"
            path.contains("/sdk/v1/installations/") -> "put"
            path.endsWith("/sdk/v1/events/notifications/") -> "notifications"
            else -> "devices"
        }
        val installationId: String
            get() = when (kind) {
                "put" -> path.substringAfter("/sdk/v1/installations/").trimEnd('/')
                "delete" -> path.substringAfter("/sdk/v1/installations/").removeSuffix("/delete-recipient/")
                else -> body.optString("installation_id")
            }
    }

    private class Installation(val secret: String, var revision: Long, val createdRevision: Long)

    private class Answer(
        val request: String,
        val status: Int?,
        val error: String?,
        val body: String,
        val headers: Map<String, String>,
        var times: Int,
        val hold: Boolean,
    ) {
        fun matches(kind: String) = times > 0 && (request == kind || (request == "events" && kind in EVENT_KINDS))
    }

    val requests = mutableListOf<Recorded>()
    private val installations = HashMap<String, Installation>()
    private val answers = mutableListOf<Answer>()
    private val held = ArrayDeque<CompletableDeferred<Unit>>()

    fun seed(id: String, secret: String, revision: Long, createdRevision: Long) {
        installations[id] = Installation(secret, revision, createdRevision)
    }

    fun knows(id: String) = id in installations

    fun addAnswers(json: JSONArray, placeholders: Placeholders) {
        for (index in 0 until json.length()) {
            val answer = json.getJSONObject(index)
            val headers = answer.optJSONObject("headers")
            answers.add(
                Answer(
                    request = answer.getString("request"),
                    status = if (answer.has("status")) answer.getInt("status") else null,
                    error = if (answer.has("error")) answer.getString("error") else null,
                    body = answer.opt("body")?.let { placeholders.given(it.toString()) } ?: "",
                    headers = headers?.keys()?.asSequence()?.associate { it.lowercase() to headers.getString(it) }.orEmpty(),
                    times = answer.optInt("times", 1),
                    hold = answer.optBoolean("hold"),
                ),
            )
        }
    }

    /** Answers the oldest held request. */
    fun release() {
        held.removeFirstOrNull()?.complete(Unit) ?: throw AssertionError("No request is held")
    }

    /** A relaunch: held requests belong to the process that ended. */
    fun forgetHeld() = held.clear()

    override suspend fun execute(request: HttpRequest): HttpResponse {
        val recorded = Recorded(request.url, JSONObject(request.body), request.headers)
        requests.add(recorded)
        val answer = answers.firstOrNull { it.matches(recorded.kind) }?.also { it.times-- }
        if (answer != null) {
            if (answer.hold) {
                val gate = CompletableDeferred<Unit>()
                held.addLast(gate)
                gate.await()
            }
            when (answer.error) {
                "network" -> throw IOException("network error")
                "timeout" -> awaitCancellation()
                "committed_then_network" -> {
                    model(recorded)
                    throw IOException("network error")
                }
            }
            if (answer.status != null) return HttpResponse(answer.status, answer.body, answer.headers)
        }
        return model(recorded)
    }

    private fun model(recorded: Recorded): HttpResponse = when (recorded.kind) {
        "put" -> installationModel(recorded)
        "delete" -> deleteModel(recorded)
        else -> eventsModel(recorded)
    }

    private fun deleteModel(request: Recorded): HttpResponse {
        val installation = installations[request.installationId]
        if (installation == null || installation.secret != request.body.optString("installation_secret")) return HttpResponse(404, "{}")
        installations.remove(request.installationId)
        return HttpResponse(204, "")
    }

    private fun installationModel(request: Recorded): HttpResponse {
        val id = request.installationId
        if (!VERSION_4.matches(id)) return HttpResponse(404, "{}")
        val secret = request.body.getString("installation_secret")
        val revision = request.body.getLong("revision")
        val installation = installations[id]
            ?: return HttpResponse(201, "").also { installations[id] = Installation(secret, revision, revision) }
        if (installation.secret != secret) return HttpResponse(404, "{}")
        if (revision < installation.revision) return HttpResponse(409, JSONObject().put("revision", installation.revision).toString())
        if (revision == installation.revision && revision == installation.createdRevision) return HttpResponse(201, "")
        installation.revision = revision
        return HttpResponse(204, "")
    }

    private fun eventsModel(request: Recorded): HttpResponse {
        val installation = installations[request.installationId]
        if (installation == null || installation.secret != request.body.optString("installation_secret")) {
            return HttpResponse(400, """{"installation_id": ["Installation not found."]}""")
        }
        val count = request.body.optJSONArray("events")?.length() ?: 0
        if (count == 0 || count > 100) return HttpResponse(400, """{"events": ["Invalid."]}""")
        return HttpResponse(204, "")
    }

    private companion object {
        val EVENT_KINDS = setOf("notifications", "devices")
        val VERSION_4 = Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}")
    }
}
