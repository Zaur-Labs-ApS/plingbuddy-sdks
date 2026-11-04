package dk.zaur.plingbuddy.sdk

import android.content.Context
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.util.UUID

/** The operations the bridge forwards to; [PlingBuddy] in production, a fake in tests. */
internal interface BridgeTarget {
    fun initialize(configuration: Configuration, externalId: String?, recipientData: RecipientData?, deviceProperties: Map<String, Any?>?)
    fun login(externalId: String, identityToken: String?)
    fun logout()
    fun setRecipientData(recipientData: RecipientData)
    fun setNotificationPreference(preference: NotificationPreference)
    fun setTags(tags: Map<String, Any?>)
    fun removeTags(keys: List<String>)
    fun setDeviceProperties(properties: Map<String, Any?>)

    /** Saves the deletion before it returns, so a command after it is held; the outcome is awaited. */
    fun deleteRecipient(): Deferred<DeletionOutcome>
    suspend fun askForPermission(settingsPrompt: SettingsPrompt?): Boolean
    fun permissionStatus(): PermissionStatus
    suspend fun pushToken(): String?
    fun setErrorListener(listener: ((PlingBuddyError) -> Unit)?)
}

/**
 * The framework-neutral command API of `spec/bridge.md`, so a framework SDK
 * (Flutter, React Native, ...) is only a translation layer. Arguments,
 * results and event payloads are JSON text. Results and events are delivered
 * on the main thread.
 *
 * The bridge validates arguments and applies defaults, so wrappers don't
 * repeat the rules; the data rules are checked behind it and reported as
 * `error` events.
 */
class Bridge internal constructor(
    private val target: BridgeTarget,
    private val scope: CoroutineScope,
) {
    /** A command's answer: [resultJson] on success, or an error [code] and [message]. */
    fun interface ResultCallback {
        fun onResult(resultJson: String?, code: String?, message: String?)
    }

    /** Receives the bridge's events: `error` and `identityTokenRequested`. */
    fun interface EventListener {
        fun onEvent(name: String, payloadJson: String)
    }

    private class OpenRequest(val id: String, val externalId: String, val answer: CompletableDeferred<String?>)

    private val lock = Any()
    private var listener: EventListener? = null
    private val buffered = ArrayDeque<Pair<String, String>>()
    private var openRequest: OpenRequest? = null

    init {
        target.setErrorListener { error ->
            emit(
                ERROR_EVENT,
                JSONObject()
                    .put("code", error.code)
                    .put("message", error.message)
                    .put("field", error.field ?: JSONObject.NULL)
                    .put("transient", error.transient)
                    .toString(),
            )
        }
    }

    /**
     * Runs [command] with [argumentsJson], a JSON object, and answers through
     * [callback]: the result as JSON text, or the error code `not_implemented`
     * or `malformed_arguments`. An argument the command doesn't know is ignored.
     */
    fun handle(command: String, argumentsJson: String, callback: ResultCallback) {
        val arguments = try {
            JSONObject(argumentsJson.ifBlank { "{}" })
        } catch (error: JSONException) {
            callback.onResult(null, MALFORMED_ARGUMENTS, "The arguments aren't a JSON object")
            return
        }
        try {
            run(command, Arguments(arguments), callback)
        } catch (malformed: MalformedArgument) {
            callback.onResult(null, MALFORMED_ARGUMENTS, malformed.message)
        }
    }

    /**
     * Attaches [listener], or detaches it with null. Events raised while none
     * is attached are kept, at most 50 (oldest dropped), and delivered in
     * order on attach; an open identity token request is delivered too while
     * its 10 s run.
     */
    fun setEventListener(listener: EventListener?) {
        if (listener == null) {
            synchronized(lock) { this.listener = null }
            return
        }
        val delivered = synchronized(lock) {
            this.listener = listener
            val pending = buffered.toList() + listOfNotNull(openRequest?.let { IDENTITY_TOKEN_REQUESTED to requestPayload(it) })
            buffered.clear()
            pending
        }
        delivered.forEach { (name, payload) -> listener.onEvent(name, payload) }
    }

    private fun run(command: String, arguments: Arguments, callback: ResultCallback) {
        val done = { result: Any? -> callback.onResult(jsonText(result).removeSurrounding("[", "]"), null, null) }
        when (command) {
            "initialize" -> {
                val provider = if (arguments.bool("hasIdentityTokenProvider") == true) IdentityTokenProvider(::requestIdentityToken) else null
                val configuration = Configuration(
                    applicationId = arguments.requiredString("applicationId"),
                    baseUrl = arguments.string("baseUrl") ?: PlingBuddy.PRODUCTION_URL,
                    showNotificationsInForeground = arguments.bool("showNotificationsInForeground"),
                    fetchLocaleAndTimezone = arguments.bool("fetchLocaleAndTimezone") ?: false,
                    identityTokenProvider = provider,
                )
                target.initialize(
                    configuration,
                    arguments.string("externalId"),
                    arguments.objectArgument("recipientData")?.let { recipientData(Arguments(it)) },
                    arguments.objectArgument("deviceProperties")?.let(::map),
                )
                done(null)
            }
            "login" -> {
                target.login(arguments.requiredString("externalId"), arguments.string("identityToken"))
                done(null)
            }
            "logout" -> {
                target.logout()
                done(null)
            }
            "setRecipientData" -> {
                target.setRecipientData(recipientData(arguments))
                done(null)
            }
            "setNotificationPreference" -> {
                target.setNotificationPreference(notificationPreference("preference", arguments.requiredString("preference")))
                done(null)
            }
            "setTags" -> {
                target.setTags(map(arguments.requiredObject("tags")))
                done(null)
            }
            "removeTags" -> {
                target.removeTags(arguments.requiredStrings("keys"))
                done(null)
            }
            "setDeviceProperties" -> {
                target.setDeviceProperties(map(arguments.requiredObject("properties")))
                done(null)
            }
            "askForPermission" -> {
                val prompt = arguments.objectArgument("settingsPrompt")?.let { json ->
                    val promptArguments = Arguments(json)
                    SettingsPrompt(
                        title = promptArguments.string("title"),
                        message = promptArguments.string("message"),
                        openButton = promptArguments.string("openButton"),
                        cancelButton = promptArguments.string("cancelButton"),
                    )
                }
                scope.launch { done(target.askForPermission(prompt)) }
            }
            "deleteRecipient" -> {
                val outcome = target.deleteRecipient()
                scope.launch { done(outcome.await().wireName) }
            }
            "permissionStatus" -> done(target.permissionStatus().wireName)
            "pushToken" -> scope.launch { done(target.pushToken()) }
            "provideIdentityToken" -> {
                val requestId = arguments.requiredString("requestId")
                val token = arguments.string("token")
                val failed = arguments.bool("failed") ?: false
                val request = synchronized(lock) { openRequest?.takeIf { it.id == requestId } }
                if (failed) request?.answer?.completeExceptionally(IdentityTokenRequestFailed()) else request?.answer?.complete(token)
                done(null)
            }
            else -> callback.onResult(null, NOT_IMPLEMENTED, "Unknown command $command")
        }
    }

    /**
     * The provider behind `hasIdentityTokenProvider`: raises
     * `identityTokenRequested` and waits up to 10 s for the matching
     * `provideIdentityToken`. A reply with `failed` and no answer in time
     * throw [IdentityTokenRequestFailed], so the SDK asks again later.
     */
    private suspend fun requestIdentityToken(externalId: String): String? {
        val request = OpenRequest(UUID.randomUUID().toString(), externalId, CompletableDeferred())
        val listener = synchronized(lock) {
            openRequest = request
            listener
        }
        listener?.onEvent(IDENTITY_TOKEN_REQUESTED, requestPayload(request))
        return try {
            // Wrapped, so a timeout (null) differs from a reply of no token.
            val answer = withTimeoutOrNull(IDENTITY_TOKEN_TIMEOUT_MILLIS) { Result.success(request.answer.await()) }
                ?: throw IdentityTokenRequestFailed()
            answer.getOrNull()
        } finally {
            synchronized(lock) { if (openRequest === request) openRequest = null }
        }
    }

    private fun requestPayload(request: OpenRequest) =
        JSONObject().put("requestId", request.id).put("externalId", request.externalId).toString()

    private fun emit(name: String, payload: String) {
        val listener = synchronized(lock) {
            listener ?: run {
                if (buffered.size == MAX_BUFFERED_EVENTS) buffered.removeFirst()
                buffered.addLast(name to payload)
                null
            }
        }
        listener?.onEvent(name, payload)
    }

    private fun recipientData(arguments: Arguments) = RecipientData(
        email = arguments.string("email"),
        country = arguments.string("country"),
        language = arguments.string("language"),
        timezone = arguments.string("timezone"),
        metadata = arguments.objectArgument("metadata")?.let(::map),
        notificationPreference = arguments.string("notificationPreference")?.let { notificationPreference("notificationPreference", it) },
    )

    /** A wrapper maps its own enum to the wire name, so any other value is its bug, like a wrong JSON type. */
    private fun notificationPreference(name: String, value: String) =
        NotificationPreference.fromWireName(value) ?: throw MalformedArgument("$name must be \"all\" or \"required\"")

    @Suppress("UNCHECKED_CAST")
    private fun map(json: JSONObject): Map<String, Any?> = fromJson(json) as Map<String, Any?>

    /** A command's arguments, read with the types `spec/bridge.md` gives them. */
    private class Arguments(private val json: JSONObject) {
        fun string(name: String): String? = when (val value = json.opt(name)) {
            null, JSONObject.NULL -> null
            is String -> value
            else -> throw MalformedArgument("$name must be a string")
        }

        fun requiredString(name: String): String = string(name) ?: throw MalformedArgument("$name is required")

        fun bool(name: String): Boolean? = when (val value = json.opt(name)) {
            null, JSONObject.NULL -> null
            is Boolean -> value
            else -> throw MalformedArgument("$name must be true or false")
        }

        fun objectArgument(name: String): JSONObject? = when (val value = json.opt(name)) {
            null, JSONObject.NULL -> null
            is JSONObject -> value
            else -> throw MalformedArgument("$name must be an object")
        }

        fun requiredObject(name: String): JSONObject = objectArgument(name) ?: throw MalformedArgument("$name is required")

        fun requiredStrings(name: String): List<String> {
            val array = json.opt(name) as? JSONArray ?: throw MalformedArgument("$name must be an array of strings")
            return (0 until array.length()).map { array.opt(it) as? String ?: throw MalformedArgument("$name must be an array of strings") }
        }
    }

    private class MalformedArgument(message: String) : Exception(message)

    companion object {
        @Volatile
        private var shared: Bridge? = null

        /** The process-wide bridge, made on first use; only framework wrappers use it. */
        @JvmStatic
        fun shared(context: Context): Bridge = shared ?: synchronized(this) {
            shared ?: Bridge(PlingBuddyBridgeTarget(context.applicationContext), PlingBuddy.scope).also { shared = it }
        }

        internal const val ERROR_EVENT = "error"
        internal const val IDENTITY_TOKEN_REQUESTED = "identityTokenRequested"
        internal const val NOT_IMPLEMENTED = "not_implemented"
        internal const val MALFORMED_ARGUMENTS = "malformed_arguments"
        internal const val MAX_BUFFERED_EVENTS = 50
        internal const val IDENTITY_TOKEN_TIMEOUT_MILLIS = 10_000L
    }
}
