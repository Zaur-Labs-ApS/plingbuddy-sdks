package dk.zaur.plingbuddy.sdk.conformance

import android.content.Context
import dk.zaur.plingbuddy.sdk.AcceptedValues
import dk.zaur.plingbuddy.sdk.BackendClient
import dk.zaur.plingbuddy.sdk.Brain
import dk.zaur.plingbuddy.sdk.Configuration
import dk.zaur.plingbuddy.sdk.Credentials
import dk.zaur.plingbuddy.sdk.ErrorReporter
import dk.zaur.plingbuddy.sdk.EventCredentials
import dk.zaur.plingbuddy.sdk.EventEndpoint
import dk.zaur.plingbuddy.sdk.EventQueue
import dk.zaur.plingbuddy.sdk.IdentityTokenProvider
import dk.zaur.plingbuddy.sdk.PlingBuddy
import dk.zaur.plingbuddy.sdk.PlingBuddyError
import dk.zaur.plingbuddy.sdk.NotificationPreference
import dk.zaur.plingbuddy.sdk.RecipientData
import dk.zaur.plingbuddy.sdk.Record
import dk.zaur.plingbuddy.sdk.RecordEntry
import dk.zaur.plingbuddy.sdk.State
import dk.zaur.plingbuddy.sdk.StateCodec
import dk.zaur.plingbuddy.sdk.StateStore
import dk.zaur.plingbuddy.sdk.cutToCodePoints
import dk.zaur.plingbuddy.sdk.fromJson
import dk.zaur.plingbuddy.sdk.optStringOrNull
import dk.zaur.plingbuddy.sdk.stateFile
import kotlinx.coroutines.CompletableJob
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.test.fail

/**
 * Runs one conformance scenario against the real [Brain], with a fake
 * backend, clock and platform, as `spec/conformance/README.md` describes.
 */
@OptIn(ExperimentalCoroutinesApi::class)
internal class ConformanceRun(private val context: Context, private val scenario: JSONObject) {
    private val placeholders = Placeholders()
    private val scheduler = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(scheduler)
    private val start = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSX", Locale.ROOT).parse("2026-10-01T10:00:00.000Z")!!.time
    private val clock = { start + scheduler.currentTime }
    private val file = stateFile(context)
    private val errors = mutableListOf<PlingBuddyError>()
    private val identityTokenRequests = mutableListOf<String>()
    private val results = mutableMapOf<String, Any?>()
    private val pendingResults = mutableMapOf<String, Deferred<Any?>>()
    private val queue = EventQueue(context, clock = clock)
    private val backend = FakeBackend()
    private lateinit var platform: FakePlatform
    private lateinit var brain: Brain
    private lateinit var scope: CoroutineScope
    private var process: CompletableJob = SupervisorJob()

    fun run() {
        val previousZone = TimeZone.getDefault()
        TimeZone.setDefault(TimeZone.getTimeZone("UTC"))
        try {
            val given = scenario.optJSONObject("given") ?: JSONObject()
            platform = FakePlatform(given.optJSONObject("platform"))
            given.optJSONObject("backend")?.let { backendJson ->
                backendJson.optJSONArray("installations")?.let { seeds ->
                    for (index in 0 until seeds.length()) {
                        val seed = seeds.getJSONObject(index)
                        backend.seed(
                            placeholders.given(seed.getString("id")),
                            placeholders.given(seed.getString("secret")),
                            seed.getLong("revision"),
                            seed.getLong("createdRevision"),
                        )
                    }
                }
            }
            given.optJSONObject("state")?.let(::writeGivenState)
            given.optJSONObject("backend")?.optJSONArray("answers")?.let { backend.addAnswers(it, placeholders) }
            given.optJSONArray("queue")?.let(::queueGivenEvents)
            startProcess(platform.inForeground)
            val steps = scenario.getJSONArray("when")
            for (index in 0 until steps.length()) runStep(index.toString(), steps.getJSONObject(index))
            check(scenario.getJSONObject("then"), "then")
        } finally {
            process.cancel()
            TimeZone.setDefault(previousZone)
        }
    }

    private fun startProcess(inForeground: Boolean) {
        process.cancel()
        process = SupervisorJob()
        scope = CoroutineScope(dispatcher + process)
        backend.forgetHeld()
        platform.newProcess(inForeground)
        val reporter = ErrorReporter { it.run() }.apply { listener = { errors.add(it) } }
        val store = StateStore(file, queue, { platform.anchor }, reporter)
        brain = Brain(store, queue, platform, BackendClient(backend, clock), reporter, scope, clock)
    }

    private fun settle() = scheduler.runCurrent()

    private fun runStep(key: String, step: JSONObject) {
        when {
            step.has("call") -> {
                call(key, step)
                settle()
            }
            step.has("together") -> {
                val calls = step.getJSONArray("together")
                for (index in 0 until calls.length()) call("$key.$index", calls.getJSONObject(index))
                settle()
            }
            step.has("lifecycle") -> {
                when (val lifecycle = step.getString("lifecycle")) {
                    "foreground" -> platform.foreground()
                    "background" -> platform.background()
                    "relaunch" -> startProcess(step.optBoolean("inForeground", true))
                    else -> fail("Unknown lifecycle step $lifecycle")
                }
                settle()
            }
            step.has("advance") -> {
                scheduler.advanceTimeBy(step.getLong("advance"))
                settle()
            }
            step.has("platform") -> platform.apply(step.getJSONObject("platform"))
            step.has("release") -> {
                backend.release()
                settle()
            }
            step.has("queue") -> {
                val queued = step.getJSONObject("queue")
                val stamp = EventCredentials.from(StateStore.peek(file))?.installationId
                queue.add(endpoint(queued.getString("endpoint")), stamp, queued.getJSONObject("event"))
            }
            step.has("backend") -> backend.addAnswers(step.getJSONObject("backend").getJSONArray("answers"), placeholders)
            step.has("expect") -> check(step.getJSONObject("expect"), "step $key")
            else -> fail("Unknown step $step")
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun call(key: String, step: JSONObject) {
        val arguments = step.optJSONObject("arguments") ?: JSONObject()
        when (val operation = step.getString("call")) {
            "initialize" -> brain.initialize(
                configuration(arguments),
                arguments.optStringOrNull("externalId"),
                arguments.optJSONObject("recipientData")?.let(::recipientData),
                arguments.optJSONObject("deviceProperties")?.let { fromJson(it) as Map<String, Any?> },
            )
            "login" -> brain.login(arguments.getString("externalId"), arguments.optStringOrNull("identityToken"))
            "logout" -> brain.logout()
            "setRecipientData" -> brain.setRecipientData(recipientData(arguments))
            "setNotificationPreference" -> brain.setNotificationPreference(notificationPreference(arguments.getString("preference")))
            "setTags" -> brain.setTags(fromJson(arguments.getJSONObject("tags")) as Map<String, Any?>)
            "removeTags" -> brain.removeTags(fromJson(arguments.getJSONArray("keys")) as List<String>)
            "setDeviceProperties" -> brain.setDeviceProperties(fromJson(arguments.getJSONObject("properties")) as Map<String, Any?>)
            "askForPermission" -> pendingResults[key] = scope.async { brain.askForPermission(null) }
            "permissionStatus" -> results[key] = brain.permissionStatus().let { status -> if (status.name == "NOT_DETERMINED") "notDetermined" else status.name.lowercase() }
            "pushToken" -> pendingResults[key] = scope.async { brain.pushToken() }
            "deleteRecipient" -> {
                // Saved before the call returns, as when an app awaits it in a coroutine.
                val outcome = brain.deleteRecipient()
                pendingResults[key] = scope.async { outcome.await().wireName }
            }
            else -> fail("Unknown operation $operation")
        }
    }

    private fun configuration(arguments: JSONObject): Configuration {
        val answers = arguments.optJSONArray("identityTokenProvider")?.let { json ->
            ArrayDeque((0 until json.length()).map { if (json.isNull(it)) null else json.get(it) })
        }
        val provider = answers?.let { remaining ->
            IdentityTokenProvider { externalId ->
                identityTokenRequests.add(externalId)
                when (val answer = remaining.removeFirstOrNull()) {
                    is JSONObject -> throw IOException(answer.getString("fails"))
                    else -> answer as String?
                }
            }
        }
        return Configuration(
            applicationId = arguments.getString("applicationId"),
            baseUrl = arguments.optStringOrNull("baseUrl") ?: PlingBuddy.PRODUCTION_URL,
            showNotificationsInForeground = if (arguments.has("showNotificationsInForeground") && !arguments.isNull("showNotificationsInForeground")) arguments.getBoolean("showNotificationsInForeground") else null,
            fetchLocaleAndTimezone = arguments.optBoolean("fetchLocaleAndTimezone"),
            identityTokenProvider = provider,
        )
    }

    @Suppress("UNCHECKED_CAST")
    private fun recipientData(json: JSONObject) = RecipientData(
        email = json.optStringOrNull("email"),
        country = json.optStringOrNull("country"),
        language = json.optStringOrNull("language"),
        timezone = json.optStringOrNull("timezone"),
        metadata = json.optJSONObject("metadata")?.let { fromJson(it) as Map<String, Any?> },
        notificationPreference = json.optStringOrNull("notificationPreference")?.let(::notificationPreference),
    )

    private fun notificationPreference(wireName: String) = NotificationPreference.entries.first { it.wireName == wireName }

    private fun endpoint(wireName: String) = EventEndpoint.entries.first { it.wireName == wireName }

    private fun writeGivenState(json: JSONObject) {
        fun text(key: String) = json.optStringOrNull(key)?.let(placeholders::given)
        val state = State(
            applicationId = text("applicationId")!!,
            baseUrl = text("baseUrl")!!,
            installationId = text("installationId") ?: Credentials.newInstallationId(),
            installationSecret = text("installationSecret") ?: Credentials.newInstallationSecret(),
            anchor = text("anchor") ?: platform.anchor!!,
        )
        state.revision = json.optLong("revision", 0)
        state.externalId = json.optStringOrNull("externalId")
        json.optJSONObject("recipient")?.let { recipient ->
            for (key in recipient.keys()) {
                when (key) {
                    Record.METADATA, Record.TAGS -> {
                        val entries = if (key == Record.METADATA) state.record.metadata else state.record.tags
                        val values = recipient.getJSONObject(key)
                        for (entryKey in values.keys()) entries[entryKey] = RecordEntry(values.get(entryKey), 0)
                    }
                    else -> state.record.fields[key] = RecordEntry(recipient.get(key), 0)
                }
            }
        }
        json.optJSONArray("dirty")?.let { dirty ->
            for (index in 0 until dirty.length()) {
                val key = dirty.getString(index)
                val entry = when {
                    key.startsWith("${Record.METADATA}.") -> state.record.metadata[key.substringAfter('.')]
                    key.startsWith("${Record.TAGS}.") -> state.record.tags[key.substringAfter('.')]
                    else -> state.record.fields[key]
                }
                entry!!.mark = state.newMark()
            }
        }
        state.deviceProperties = json.optJSONObject("deviceProperties") ?: JSONObject()
        state.lastAcceptedToken = json.optStringOrNull("lastAcceptedToken")
        state.lastPermission = json.optStringOrNull("lastPermission")
        if (json.optBoolean("accepted")) {
            val (appVersion, operatingSystemVersion) = platform.facts()
            state.accepted = AcceptedValues(
                externalId = state.externalId,
                providerToken = state.lastAcceptedToken,
                appVersion = cutToCodePoints(appVersion, 255),
                operatingSystemVersion = cutToCodePoints(operatingSystemVersion, 255),
                environment = null,
                deviceProperties = state.deviceProperties.toString(),
                locale = emptyMap(),
            )
            if (!backend.knows(state.installationId)) backend.seed(state.installationId, state.installationSecret, state.revision, 1)
        }
        file.parentFile?.mkdirs()
        file.writeText(StateCodec.encode(state).toString())
    }

    private fun queueGivenEvents(json: JSONArray) {
        for (index in 0 until json.length()) {
            val queued = json.getJSONObject(index)
            val stamp = queued.optStringOrNull("installation")?.let(placeholders::given)
            repeat(queued.optInt("repeat", 1)) {
                queue.add(endpoint(queued.getString("endpoint")), stamp, queued.getJSONObject("event"))
            }
        }
    }

    /** Checks `then` (or an `expect` step) in the README's order, so `puts` binds placeholders first. */
    private fun check(expected: JSONObject, where: String) {
        val name = "${scenario.getString("name")} ($where)"
        val puts = backend.requests.filter { it.kind == "put" }
        val deletes = backend.requests.filter { it.kind == "delete" }
        val eventRequests = backend.requests.filter { it.kind == "notifications" || it.kind == "devices" }
        expected.optJSONArray("puts")?.let { checkPuts(name, it, puts) }
        if (expected.has("putCount")) assertEquals(expected.getInt("putCount"), puts.size, "$name: putCount")
        expected.optJSONArray("deletes")?.let { checkDeletes(name, it, deletes) }
        if (expected.has("deleteCount")) assertEquals(expected.getInt("deleteCount"), deletes.size, "$name: deleteCount")
        expected.optJSONArray("events")?.let { checkEvents(name, it, eventRequests) }
        expected.optJSONObject("state")?.let { checkState(name, it) }
        expected.optJSONArray("queue")?.let { checkQueue(name, it) }
        expected.optJSONArray("errors")?.let { checkErrors(name, it) }
        expected.optJSONArray("errorTextExcludes")?.let { excludes ->
            for (index in 0 until excludes.length()) {
                val text = placeholders.substitute(excludes.getString(index))
                for (error in errors) {
                    assertTrue(listOf(error.code, error.message, error.field.orEmpty()).none { it.contains(text) }, "$name: an error contains $text: $error")
                }
            }
        }
        expected.optJSONObject("results")?.let { checkResults(name, it) }
        expected.optJSONArray("identityTokenRequests")?.let { requests ->
            assertEquals((0 until requests.length()).map { requests.getString(it) }, identityTokenRequests, "$name: identityTokenRequests")
        }
    }

    private fun checkPuts(name: String, expected: JSONArray, actual: List<FakeBackend.Recorded>) {
        assertEquals(expected.length(), actual.size, "$name: number of PUTs; sent ${actual.map { it.body }}")
        for (index in 0 until expected.length()) {
            val entry = expected.getJSONObject(index)
            val request = actual[index]
            val label = "$name: PUT $index ${request.body}"
            if (entry.has("installation")) assertTrue(placeholders.match(entry.getString("installation"), request.installationId), "$label: installation")
            if (entry.has("revision")) assertEquals(entry.getLong("revision"), request.body.getLong("revision"), "$label: revision")
            entry.optJSONObject("body")?.let { body ->
                for (key in body.keys()) {
                    assertTrue(request.body.has(key) && placeholders.matches(body.get(key), request.body.get(key)), "$label: $key should be ${body.get(key)}")
                }
            }
            entry.optJSONArray("absent")?.let { absent ->
                for (keyIndex in 0 until absent.length()) assertTrue(!request.body.has(absent.getString(keyIndex)), "$label: ${absent.getString(keyIndex)} should be absent")
            }
            if (entry.has("authorization")) {
                val expectedHeader = entry.optStringOrNull("authorization")?.let { "Bearer $it" }
                assertEquals(expectedHeader, request.headers["Authorization"], "$label: authorization")
            }
            if (entry.has("url")) assertEquals(placeholders.substitute(entry.getString("url")), request.url, "$label: url")
        }
    }

    private fun checkDeletes(name: String, expected: JSONArray, actual: List<FakeBackend.Recorded>) {
        assertEquals(expected.length(), actual.size, "$name: number of deletes; sent ${actual.map { it.url }}")
        for (index in 0 until expected.length()) {
            val entry = expected.getJSONObject(index)
            val request = actual[index]
            val label = "$name: delete $index ${request.body}"
            if (entry.has("installation")) assertTrue(placeholders.match(entry.getString("installation"), request.installationId), "$label: installation")
            entry.optJSONObject("body")?.let { body -> assertTrue(placeholders.matches(body, request.body), "$label: body should be $body") }
            if (entry.has("authorization")) {
                val expectedHeader = entry.optStringOrNull("authorization")?.let { "Bearer $it" }
                assertEquals(expectedHeader, request.headers["Authorization"], "$label: authorization")
            }
        }
    }

    private fun checkEvents(name: String, expected: JSONArray, actual: List<FakeBackend.Recorded>) {
        assertEquals(expected.length(), actual.size, "$name: number of event requests; sent ${actual.map { it.kind to types(it) }}")
        for (index in 0 until expected.length()) {
            val entry = expected.getJSONObject(index)
            val request = actual[index]
            val label = "$name: event request $index"
            assertEquals(entry.getString("endpoint"), request.kind, "$label: endpoint")
            if (entry.has("installation")) assertTrue(placeholders.match(entry.getString("installation"), request.installationId), "$label: installation")
            entry.optJSONArray("types")?.let { types ->
                assertEquals((0 until types.length()).map { types.getString(it) }.sorted(), types(request).sorted(), "$label: types")
            }
            if (entry.has("count")) assertEquals(entry.getInt("count"), types(request).size, "$label: count")
        }
    }

    private fun types(request: FakeBackend.Recorded): List<String> {
        val events = request.body.getJSONArray("events")
        return (0 until events.length()).map { events.getJSONObject(it).getString("event_type") }
    }

    private fun checkState(name: String, expected: JSONObject) {
        val state = StateStore.peek(file) ?: fail("$name: no state was stored")
        for (key in expected.keys()) {
            val label = "$name: state $key"
            when (key) {
                "installationId" -> assertTrue(placeholders.match(expected.getString(key), state.installationId), label)
                "revision" -> assertEquals(expected.getLong(key), state.revision, label)
                "accepted" -> assertEquals(expected.getBoolean(key), state.isAccepted, label)
                "externalId" -> assertEquals(expected.optStringOrNull(key), state.externalId, label)
                "applicationId" -> assertEquals(expected.getString(key), state.applicationId, label)
                "baseUrl" -> assertEquals(expected.getString(key), state.baseUrl, label)
                "lastPermission" -> assertEquals(expected.optStringOrNull(key), state.lastPermission, label)
                "lastAcceptedToken" -> assertEquals(expected.optStringOrNull(key), state.lastAcceptedToken, label)
                else -> fail("$label isn't a state field the runner knows")
            }
        }
    }

    private fun checkQueue(name: String, expected: JSONArray) {
        val actual = queue.pending().map { Triple(it.endpoint.wireName, it.installationId, it.event.getString("event_type")) }
        assertEquals(expected.length(), actual.size, "$name: queue holds $actual")
        val remaining = actual.toMutableList()
        for (index in 0 until expected.length()) {
            val entry = expected.getJSONObject(index)
            val expectedInstallation = entry.optStringOrNull("installation")
            val found = remaining.firstOrNull { (endpoint, installation, type) ->
                endpoint == entry.getString("endpoint") && type == entry.getString("type") &&
                    (if (expectedInstallation == null) installation == null else placeholders.match(expectedInstallation, installation))
            } ?: fail("$name: queue lacks $entry; it holds $actual")
            remaining.remove(found)
        }
    }

    private fun checkErrors(name: String, expected: JSONArray) {
        assertEquals(expected.length(), errors.size, "$name: errors reported: $errors")
        for (index in 0 until expected.length()) {
            val entry = expected.getJSONObject(index)
            assertEquals(entry.getString("code"), errors[index].code, "$name: error $index: ${errors[index]}")
            if (entry.has("field")) assertEquals(entry.optStringOrNull("field"), errors[index].field, "$name: error $index field")
            if (entry.has("transient")) assertEquals(entry.getBoolean("transient"), errors[index].transient, "$name: error $index transient")
        }
    }

    private fun checkResults(name: String, expected: JSONObject) {
        for (key in expected.keys()) {
            val actual = if (key in pendingResults) {
                val deferred = pendingResults.getValue(key)
                assertTrue(deferred.isCompleted, "$name: the call of step $key hasn't answered")
                @OptIn(ExperimentalCoroutinesApi::class)
                deferred.getCompleted()
            } else {
                results[key]
            }
            assertTrue(placeholders.matches(expected.get(key), actual), "$name: result of step $key is $actual")
        }
    }
}
