package dk.zaur.plingbuddy.sdk

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONException
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/** The device facts read before every `PUT`; the token is null without permission. */
internal class DeviceFacts(
    val permission: PermissionStatus,
    val token: String?,
    val appVersion: String,
    val operatingSystemVersion: String,
    val environment: String?,
    val locale: DeviceLocale,
)

/**
 * A desired state on its way to the backend, persisted with its revision
 * before it's sent.
 *
 * @property carriedMarks The dirty marks of the record entries it carried, by key.
 * @property accepted The values that become the last accepted ones when it's accepted.
 * @property recipientFields The fields under `recipient` it carried.
 * @property deviceFilledFields The locale fields the device's values filled in.
 * @property wasAccepted Whether its installation was accepted before.
 */
internal class Snapshot(
    val installationId: String,
    val baseUrl: String,
    val externalId: String?,
    val body: JSONObject,
    val carriedMarks: Map<String, Long>,
    val accepted: AcceptedValues,
    val recipientFields: Set<String>,
    val deviceFilledFields: Set<String>,
    val wasAccepted: Boolean,
    /** Whether an earlier `PUT` was already unconfirmed when this one was taken. */
    val followedUnconfirmed: Boolean,
)

/** What a `PUT` would carry for the record, before a snapshot is taken. */
private class RecipientCandidate(
    val recipient: JSONObject,
    val carriedMarks: Map<String, Long>,
    val deviceLocale: Map<String, String>,
)

/**
 * Reconciles the desired state with the backend through one idempotent `PUT`
 * (`spec/api.md`, *Sync*): while the desired state differs from what was
 * accepted, or a check-in is due, it takes a snapshot with the next revision,
 * persists it and sends it.
 *
 * One write at a time, in order, across the HTTP call: the loop runs under one
 * [Mutex], which stays held while a request is in flight, so a second run
 * waits for the first one's answer. A run is posted to the end of the main
 * thread's queue, so changes made in one turn become one request. The
 * engine's own flags sit under a short lock that's never held across a
 * suspension.
 */
internal class SyncEngine(
    private val store: StateStore,
    private val queue: EventQueue,
    private val client: BackendClient,
    private val platform: DevicePlatform,
    private val scope: CoroutineScope,
    private val reporter: ErrorReporter,
    private val events: QueuedEventSender,
    private val deviceEvents: DeviceEvents,
) {
    private enum class Stop { UNTIL_INITIALIZE, UNTIL_LOGIN }

    private val mutex = Mutex()
    private val syncPosted = AtomicBoolean(false)
    private val lock = Any()

    // Guarded by lock, and in memory only.
    private var stop: Stop? = null

    // Counts initialize and login calls, so an answer to a request sent before one of them can't stop the sync after it.
    private var generation = 0L
    private var newInstallationAllowed = false
    private var checkInDue = false
    private var checkedIn = false
    private var catchUpJob: Job? = null
    private var failedCatchUps = 0
    private val identityTokens = HashMap<String, String>()

    /** A refusal of the pending deletion whose drop couldn't be saved yet, which the next run saves first. */
    private var unsavedRefusal = false

    /** The callers of `deleteRecipient` waiting for its outcome, numbered in order. */
    private val deletionWaiters = ArrayList<Pair<Long, CompletableDeferred<DeletionOutcome>>>()
    private var lastWaiterNumber = 0L

    /** Counts the times [identityTokens] was cleared, so a provider's late answer isn't stored after a clear. */
    private var tokenGeneration = 0L
    private val refusedDeviceFields = HashSet<String>()

    /** The app's identity token provider; a callback, so never persisted. */
    @Volatile
    var identityTokenProvider: IdentityTokenProvider? = null

    /**
     * Runs the end of a pending deletion, deleted or refused, which answers
     * whether the deletion ended: the brain runs it under its operation lock
     * and, if it ended, applies the calls it held meanwhile, so a
     * `deleteRecipient` from another thread lands wholly before the end or
     * wholly after it. Without a brain, the end runs alone.
     */
    @Volatile
    var endDeletion: ((() -> Boolean) -> Boolean)? = null

    /**
     * The app called `deleteRecipient`, and the pending deletion is saved.
     * Restarts a stopped sync, and answers the outcome of the next attempt:
     * deleted or refused when the deletion ends, pending when the attempt
     * fails for now. A request in flight can no longer stop the sync, so its
     * refusal is met again by the deletion's own run.
     */
    fun deletionRequested(): Deferred<DeletionOutcome> {
        val outcome = CompletableDeferred<DeletionOutcome>()
        synchronized(lock) {
            deletionWaiters += ++lastWaiterNumber to outcome
            // Asked again, the deletion gets a new attempt rather than the earlier refusal.
            unsavedRefusal = false
            stop = null
            generation++
        }
        requestSync()
        return outcome
    }

    /** Answers the waiters numbered up to [upTo], or all of them when null. */
    private fun answerWaiters(outcome: DeletionOutcome, upTo: Long? = null) {
        val answered = synchronized(lock) {
            val due = deletionWaiters.filter { (number, _) -> upTo == null || number <= upTo }
            deletionWaiters.removeAll(due)
            due
        }
        for ((_, waiter) in answered) waiter.complete(outcome)
    }

    /** Every `initialize` allows one new installation again and restarts a stopped sync. */
    fun initialized() {
        synchronized(lock) {
            newInstallationAllowed = true
            stop = null
            generation++
        }
        requestSync()
    }

    /** A `login`: keeps [identityToken] for [externalId] and restarts a sync an identity refusal stopped. */
    fun loggedIn(externalId: String, identityToken: String?) {
        synchronized(lock) {
            if (stop == Stop.UNTIL_LOGIN) stop = null
            if (identityToken != null) identityTokens[externalId] = identityToken
            generation++
        }
        requestSync()
    }

    /**
     * A `logout`, which needs no identity token: forgets the tokens and
     * restarts a sync an identity refusal stopped, so the sign-out is sent. An
     * answer to a request still in flight for the user who left no longer stops it.
     */
    fun loggedOut() {
        synchronized(lock) {
            if (stop == Stop.UNTIL_LOGIN) stop = null
            clearIdentityTokens()
            generation++
        }
        requestSync()
    }

    /**
     * The user or the scope changed, so the identity tokens, which belong to
     * the previous user or application, are forgotten.
     */
    fun userChanged() = synchronized(lock) { clearIdentityTokens() }

    /** Call with [lock] held. */
    private fun clearIdentityTokens() {
        identityTokens.clear()
        tokenGeneration++
    }

    /**
     * The app came to the foreground; the first time in the process, a
     * check-in is due. It ends the wait of an installation made by a deletion.
     */
    fun foreground() {
        synchronized(lock) {
            if (!checkedIn) {
                checkedIn = true
                checkInDue = true
            }
        }
        if (store.read { it.awaitingForeground } == true) store.update { it.awaitingForeground = false }
        requestSync()
    }

    /** Runs the loop after the current turn of the main thread, then a round of the event sender. */
    fun requestSync() {
        if (!syncPosted.compareAndSet(false, true)) return
        scope.launch {
            syncPosted.set(false)
            mutex.withLock { runLoop() }
            events.requestRound()
        }
    }

    /** Reads the push token, giving up after 15 s, because FCM hangs without answering when offline. */
    suspend fun fetchToken(): String? = try {
        withTimeoutOrNull(TOKEN_TIMEOUT_MILLIS) { platform.pushToken() }
    } catch (error: CancellationException) {
        if (!currentCoroutineContext().isActive) throw error
        null
    } catch (error: Exception) {
        reporter.report(ErrorCode.PERMISSION_ERROR, "The push token couldn't be read: ${error.javaClass.simpleName}")
        null
    }

    private suspend fun runLoop() {
        // Callers who asked before this run get its outcome; a later caller's own run attempts again.
        val waitingBefore = synchronized(lock) { lastWaiterNumber }
        try {
            loop()
        } finally {
            answerWaiters(DeletionOutcome.PENDING, upTo = waitingBefore)
        }
    }

    private suspend fun loop() {
        while (true) {
            // Before the stop: a refusal that stopped the sync still has to drop the deletion and free the held calls.
            if (synchronized(lock) { unsavedRefusal } && !deletionRefused()) return
            if (synchronized(lock) { stop } != null) return
            val step = store.read(::deletionStep) ?: return
            if (step == DeletionStep.REFUSED) {
                if (!deletionRefused()) return
                continue
            }
            if (step == DeletionStep.DELETE) {
                if (!delete(synchronized(lock) { generation })) return
                continue
            }
            val facts = readFacts() ?: return
            deviceEvents.recordPermission(facts.permission)
            val due = synchronized(lock) { checkInDue }
            val refused = synchronized(lock) { refusedDeviceFields.toSet() }
            val startedIn = synchronized(lock) { generation }
            if (step == DeletionStep.NO_DELETION) {
                val needed = store.read { state -> needsSending(state, facts, due, refused) } ?: return
                if (!needed) return
            }
            val snapshot = store.updateSaved { state -> takeSnapshot(state, facts, refused) }
            if (snapshot == null) {
                scheduleCatchUp(null)
                return
            }
            if (!handle(snapshot, put(snapshot, startedIn), startedIn)) {
                // The PUT the deletion waited for stopped the sync, so the device never got on the user to delete.
                if (step == DeletionStep.FINISHING_PUT && synchronized(lock) { stop } != null) deletionRefused()
                return
            }
        }
    }

    /** What a pending deletion needs next (`spec/api.md`, *Deleting the recipient*). */
    private enum class DeletionStep { NO_DELETION, REFUSED, FINISHING_PUT, DELETE }

    private fun deletionStep(state: State): DeletionStep {
        val deletion = state.deletion ?: return DeletionStep.NO_DELETION
        // The backend refused the login, and the user reverted: the device never got on the user to delete.
        if (state.externalId != deletion.externalId) return DeletionStep.REFUSED
        // The backend deletes the recipient the device is on there, which must be the user to delete. An
        // unconfirmed PUT, such as a logout whose answer was lost, may have moved it off the accepted user.
        val onDeletionUser = state.accepted?.externalId == deletion.externalId && !state.putUnconfirmed
        return if (onDeletionUser) DeletionStep.DELETE else DeletionStep.FINISHING_PUT
    }

    /**
     * Sends the pending deletion with the installation's credentials, and the
     * user's identity token when there's one. Answers whether the loop goes on.
     */
    private suspend fun delete(startedIn: Long): Boolean {
        // The backend asks that no events batch arrives after the delete.
        events.awaitRunningRounds()
        val request = store.read { state ->
            val body = JSONObject()
                .put("application_id", state.applicationId)
                .put("installation_secret", state.installationSecret)
            Triple(state.baseUrl + "sdk/v1/installations/${state.installationId}/delete-recipient/", body.toString(), state.deletion?.externalId)
        } ?: return false
        val (url, body, externalId) = request
        return when (val sent = sendWithIdentity(externalId, startedIn) { headers -> HttpRequest("POST", url, body, headers) }) {
            is IdentitySend.Answered -> deletionAnswered(sent.result)
            is IdentitySend.Refused -> {
                reporter.report(sent.code, sent.message)
                deletionRefused()
            }
            IdentitySend.ProviderFailed -> {
                scheduleCatchUp(null)
                false
            }
            // An initialize since it started may have brought another provider: the next turn of the loop sends again.
            IdentitySend.Superseded -> true
        }
    }

    /** Handles the answer to a delete; answers whether the loop goes on. */
    private fun deletionAnswered(result: BackendResult): Boolean {
        val response = when (result) {
            is BackendResult.Unreachable -> {
                reporter.report(ErrorCode.UNREACHABLE, "The service couldn't be reached; the SDK sends the deletion again later")
                scheduleCatchUp(null)
                return false
            }
            is BackendResult.RateLimited -> {
                reporter.report(ErrorCode.RATE_LIMITED, "The service rate limited the deletion; it's sent again after the wait")
                scheduleCatchUp(result.waitMillis)
                return false
            }
            is BackendResult.Answered -> result.response
        }
        when (response.status) {
            // A 404 is also what a retry of a delete that went through gets.
            in 200..299, 404 -> {
                deleted()
                return true
            }
            400 -> {
                val keys = try {
                    JSONObject(response.body).keys().asSequence().toSet()
                } catch (error: JSONException) {
                    emptySet()
                }
                if (APPLICATION_ID in keys) {
                    reporter.report(ErrorCode.INVALID_APPLICATION, "The service doesn't know the application id", "applicationId")
                } else {
                    reporter.report(ErrorCode.REQUEST_REFUSED, "The service refused the deletion")
                }
            }
            in 300..399 -> reporter.report(ErrorCode.REQUEST_REFUSED, "The service redirected the deletion; check the base URL")
            401, 403 -> {
                if (response.status == 403 && identityErrorCode(response.body) == "identity_verification_required") {
                    reporter.report(
                        ErrorCode.IDENTITY_VERIFICATION_REQUIRED,
                        "A signed-in user can only be deleted when the application verifies identities; the app's backend has to erase them another way",
                    )
                } else {
                    reporter.report(ErrorCode.ACCESS_DENIED, "The service answered ${response.status} without an identity error; check for a proxy or firewall in between. The SDK sends the deletion again later")
                    scheduleCatchUp(null)
                    return false
                }
            }
            else -> {
                reporter.report(ErrorCode.SERVER_ERROR, "The service answered ${response.status}; the SDK sends the deletion again later")
                scheduleCatchUp(null)
                return false
            }
        }
        return deletionRefused()
    }

    /**
     * The backend deleted the recipient: the device forgets the user, and its
     * new installation waits for the next foreground. The events left are
     * about the user it erased.
     */
    private fun deleted() = finishDeletion {
        // Emptied first: killed in between, or if the reset can't be saved, the file still has the deletion pending, and the next launch sends it again (404) and empties it again.
        queue.clear()
        store.update { it.forgetDeletedUser() }
        synchronized(lock) {
            clearIdentityTokens()
            refusedDeviceFields.clear()
            generation++
            catchUpJob?.cancel()
            catchUpJob = null
            failedCatchUps = 0
        }
        answerWaiters(DeletionOutcome.DELETED)
        true
    }

    /**
     * The deletion won't happen: it's dropped, and nothing else on the device
     * changes. Answers whether the loop goes on. A drop that can't be saved
     * would leave the deletion pending in the file, to be sent after a
     * relaunch although the app heard `refused`, so it stays pending until a
     * later run drops it, also while the sync is stopped.
     */
    private fun deletionRefused(): Boolean = finishDeletion {
        var deletion: PendingDeletion? = null
        val dropped = store.updateSaved { state ->
            deletion = state.deletion
            state.deletion = null
        } != null
        synchronized(lock) { unsavedRefusal = !dropped }
        if (dropped) {
            answerWaiters(DeletionOutcome.REFUSED)
        } else {
            store.update { it.deletion = deletion }
            scheduleCatchUp(null)
        }
        dropped
    }

    private fun finishDeletion(end: () -> Boolean): Boolean = endDeletion?.invoke(end) ?: end()

    private suspend fun readFacts(): DeviceFacts? {
        val lastAcceptedToken = (store.read { arrayOf(it.lastAcceptedToken) } ?: return null).single()
        val permission = platform.permissionStatus()
        // Sending null would take the device's pushes away until its next call,
        // so a token that can't be read is replaced by the last accepted one.
        val token = if (permission.isAllowed) fetchToken() ?: lastAcceptedToken else null
        return DeviceFacts(
            permission = permission,
            token = token,
            appVersion = cutToCodePoints(platform.appVersion(), MAX_DEVICE_FIELD_LENGTH),
            operatingSystemVersion = cutToCodePoints(platform.operatingSystemVersion(), MAX_DEVICE_FIELD_LENGTH),
            environment = platform.apnsEnvironment(),
            locale = platform.deviceLocale(),
        )
    }

    private fun needsSending(state: State, facts: DeviceFacts, checkInDue: Boolean, refused: Set<String>): Boolean {
        // A new installation made by a deletion waits for a foreground, unless the app gives it something to send.
        if (state.awaitingForeground && state.accepted == null && !state.hasAppData) return false
        val accepted = state.accepted ?: return true
        return checkInDue ||
            state.putUnconfirmed ||
            state.externalId != accepted.externalId ||
            state.record.isDirty ||
            state.deviceProperties.toString() != accepted.deviceProperties ||
            facts.token != accepted.providerToken ||
            facts.appVersion != accepted.appVersion ||
            facts.operatingSystemVersion != accepted.operatingSystemVersion ||
            facts.environment != accepted.environment ||
            recipientCandidate(state, facts, refused).deviceLocale != accepted.locale
    }

    /**
     * The record's part of a `PUT`: every dirty key, and with the locale
     * switch on, the device's language, region and time zone for each of the
     * three the app hasn't set. A value the device can't detect is left out,
     * never sent as an empty string, which the backend reads as "clear".
     */
    private fun recipientCandidate(state: State, facts: DeviceFacts, refused: Set<String>): RecipientCandidate {
        val recipient = JSONObject()
        val carried = HashMap<String, Long>()
        val deviceLocale = LinkedHashMap<String, String>()
        for (field in Record.APP_FIELDS) {
            state.record.fields[field]?.takeIf { it.mark != 0L }?.let { entry ->
                recipient.put(field, entry.value)
                carried["${Record.FIELDS}.$field"] = entry.mark
            }
        }
        for (field in Record.LOCALE_FIELDS) {
            val entry = state.record.fields[field]
            if (entry != null && entry.mark != 0L) carried["${Record.FIELDS}.$field"] = entry.mark
            val deviceValue = if (state.fetchLocaleAndTimezone && field !in refused) deviceValue(facts.locale, field) else null
            when {
                entry != null && entry.value != "" -> if (entry.mark != 0L) recipient.put(field, entry.value)
                deviceValue != null -> {
                    recipient.put(field, deviceValue)
                    deviceLocale[field] = deviceValue
                }
                entry != null && entry.mark != 0L -> recipient.put(field, entry.value)
            }
        }
        dirtyPart(state.record.metadata, Record.METADATA, carried)?.let { recipient.put(Record.METADATA, it) }
        dirtyPart(state.record.tags, Record.TAGS, carried)?.let { recipient.put(Record.TAGS, it) }
        return RecipientCandidate(recipient, carried, deviceLocale)
    }

    private fun dirtyPart(entries: Map<String, RecordEntry>, kind: String, carried: MutableMap<String, Long>): JSONObject? {
        val dirty = entries.filterValues { it.mark != 0L }
        if (dirty.isEmpty()) return null
        return JSONObject().also { json ->
            for ((key, entry) in dirty) {
                json.put(key, entry.value)
                carried["$kind.$key"] = entry.mark
            }
        }
    }

    private fun deviceValue(locale: DeviceLocale, field: String): String? = when (field) {
        Record.LANGUAGE -> locale.language
        Record.COUNTRY -> locale.region
        else -> locale.timezone
    }?.takeIf { it.isNotBlank() }

    private fun takeSnapshot(state: State, facts: DeviceFacts, refused: Set<String>): Snapshot {
        val candidate = recipientCandidate(state, facts, refused)
        val followedUnconfirmed = state.putUnconfirmed
        state.revision += 1
        state.putUnconfirmed = true
        val body = JSONObject()
            .put("application_id", state.applicationId)
            .put("installation_secret", state.installationSecret)
            .put("revision", state.revision)
            .put("external_id", state.externalId ?: JSONObject.NULL)
        if (candidate.recipient.length() > 0) body.put("recipient", candidate.recipient)
        body.put("provider", platform.provider)
            .put("provider_token", facts.token ?: JSONObject.NULL)
        facts.environment?.let { body.put("environment", it) }
        body.put("is_subscribed", facts.token != null)
            .put("app_version", facts.appVersion)
            .put("operating_system", platform.operatingSystem)
            .put("operating_system_version", facts.operatingSystemVersion)
            .put("device_properties", state.deviceProperties.deepCopy())
        return Snapshot(
            installationId = state.installationId,
            baseUrl = state.baseUrl,
            externalId = state.externalId,
            body = body,
            carriedMarks = candidate.carriedMarks,
            accepted = AcceptedValues(
                externalId = state.externalId,
                providerToken = facts.token,
                appVersion = facts.appVersion,
                operatingSystemVersion = facts.operatingSystemVersion,
                environment = facts.environment,
                deviceProperties = state.deviceProperties.toString(),
                locale = candidate.deviceLocale,
            ),
            recipientFields = candidate.recipient.keys().asSequence().toSet(),
            deviceFilledFields = candidate.deviceLocale.keys,
            wasAccepted = state.isAccepted,
            followedUnconfirmed = followedUnconfirmed,
        )
    }

    /**
     * Sends [snapshot], with the user's identity token when there's one, and
     * handles the identity refusals (`spec/api.md`, *Identity*). Answers null
     * when an identity refusal stopped the sync.
     */
    private suspend fun put(snapshot: Snapshot, startedIn: Long): BackendResult? {
        val url = snapshot.baseUrl + "sdk/v1/installations/${snapshot.installationId}/"
        return when (val sent = sendWithIdentity(snapshot.externalId, startedIn) { headers -> HttpRequest("PUT", url, snapshot.body.toString(), headers) }) {
            is IdentitySend.Answered -> sent.result
            is IdentitySend.Refused -> {
                reporter.report(sent.code, sent.message)
                stop(Stop.UNTIL_LOGIN, startedIn)
                null
            }
            IdentitySend.ProviderFailed -> {
                // It may have one later, e.g. once the app's backend is reachable: the catch-up asks again.
                scheduleCatchUp(null)
                null
            }
            IdentitySend.Superseded -> null
        }
    }

    /** How a request sent with the identity flow ended. */
    private sealed interface IdentitySend {
        /** An answer that isn't an identity refusal, or no answer. */
        class Answered(val result: BackendResult) : IdentitySend

        /** An identity refusal a new token can't fix, to report as [code]. */
        class Refused(val code: ErrorCode, val message: String) : IdentitySend

        /** The provider failed after a refusal; it may have a token later. */
        data object ProviderFailed : IdentitySend

        /** A login or initialize since the request started may have fixed what was refused; its own run sends again. */
        data object Superseded : IdentitySend
    }

    /**
     * Sends the request [build] makes, with [externalId]'s identity token when
     * there's one, asking the provider again once after a refusal of the
     * token (`spec/api.md`, *Identity*).
     */
    private suspend fun sendWithIdentity(externalId: String?, startedIn: Long, build: (Map<String, String>) -> HttpRequest): IdentitySend {
        var token = externalId?.let { synchronized(lock) { identityTokens[it] } ?: (askProvider(it) as? ProviderAnswer.Token)?.value }
        var askedAgain = false
        while (true) {
            val headers = if (token != null) mapOf("Authorization" to "Bearer $token") else emptyMap()
            val result = client.send(build(headers), Budget.REGISTRATION)
            val response = (result as? BackendResult.Answered)?.response
            if (response == null || (response.status != 401 && response.status != 403)) return IdentitySend.Answered(result)
            val code = identityErrorCode(response.body)
            // Without an identity error_code, the refusal came from something in between, such as a proxy: the
            // token stays for the catch-up's resend, and the caller reports access_denied.
            if (code !in IDENTITY_ERROR_CODES) return IdentitySend.Answered(result)
            val sentToken = token
            val superseded = synchronized(lock) {
                if (externalId != null && identityTokens[externalId] == sentToken) identityTokens.remove(externalId)
                generation != startedIn
            }
            if (superseded) return IdentitySend.Superseded
            if (code == "identity_mismatch") {
                return IdentitySend.Refused(ErrorCode.IDENTITY_MISMATCH, "The identity token is for another user than the one signed in")
            }
            if (externalId == null || identityTokenProvider == null || askedAgain) {
                val message = if (identityTokenProvider == null) {
                    "The application verifies identities, but no identity token provider was given"
                } else {
                    "The service keeps refusing the identity tokens the provider gives"
                }
                return IdentitySend.Refused(ErrorCode.IDENTITY_SETUP_ERROR, message)
            }
            askedAgain = true
            // Sending without a token would only be refused again, so only a token sends it.
            when (val answer = askProvider(externalId)) {
                is ProviderAnswer.Token -> token = answer.value
                ProviderAnswer.Failed -> return IdentitySend.ProviderFailed
                ProviderAnswer.NoToken -> {
                    if (synchronized(lock) { generation != startedIn }) return IdentitySend.Superseded
                    return IdentitySend.Refused(ErrorCode.IDENTITY_SETUP_ERROR, "The identity token provider gave no token for the signed-in user")
                }
            }
        }
    }

    /** What the identity token provider gave when asked. */
    private sealed interface ProviderAnswer {
        class Token(val value: String) : ProviderAnswer

        /** No provider, an answer of null, or a token that breaks the data rules (reported). */
        data object NoToken : ProviderAnswer

        /**
         * It threw (reported by type), a framework's provider failed (reported by the framework), or it didn't
         * answer in time: it may have one when asked later.
         */
        data object Failed : ProviderAnswer
    }

    private suspend fun askProvider(externalId: String): ProviderAnswer {
        val provider = identityTokenProvider ?: return ProviderAnswer.NoToken
        val askedIn = synchronized(lock) { tokenGeneration }
        val answer = try {
            // Wrapped, so a timeout (null) differs from a provider that answers null.
            withTimeoutOrNull(IDENTITY_TOKEN_TIMEOUT_MILLIS) { Result.success(provider.identityToken(externalId)) } ?: return ProviderAnswer.Failed
        } catch (error: CancellationException) {
            // Only the SDK's own cancellation ends the run; a provider's own cancellation counts as a failure.
            if (!currentCoroutineContext().isActive) throw error
            return ProviderAnswer.Failed
        } catch (error: IdentityTokenRequestFailed) {
            return ProviderAnswer.Failed
        } catch (error: Exception) {
            // Only the type: the provider's own error can hold its credentials, such as a request's Authorization header.
            reporter.report(ErrorCode.IDENTITY_SETUP_ERROR, "The identity token provider failed with ${error.javaClass.simpleName}")
            return ProviderAnswer.Failed
        }.getOrNull() ?: return ProviderAnswer.NoToken
        val token = try {
            DataRules.identityToken(answer)
        } catch (invalid: InvalidArgument) {
            reporter.report(invalid)
            return ProviderAnswer.NoToken
        }
        // A token asked for before a user or scope change belongs to what was left: it may go with the request
        // it was asked for, but it's never kept for the next one, which can go to another backend.
        synchronized(lock) { if (tokenGeneration == askedIn) identityTokens[externalId] = token }
        return ProviderAnswer.Token(token)
    }

    private fun identityErrorCode(body: String): String? = try {
        JSONObject(body).optStringOrNull("error_code")
    } catch (error: JSONException) {
        null
    }

    /** Handles the answer to [snapshot]; answers whether the loop goes on. */
    private fun handle(snapshot: Snapshot, result: BackendResult?, startedIn: Long): Boolean {
        when (result) {
            null -> return false
            is BackendResult.Unreachable -> {
                reporter.report(ErrorCode.UNREACHABLE, "The service couldn't be reached; the SDK sends again later")
                scheduleCatchUp(null)
                return false
            }
            is BackendResult.RateLimited -> {
                reporter.report(ErrorCode.RATE_LIMITED, "The service rate limited the SDK; it sends again after the wait")
                scheduleCatchUp(result.waitMillis)
                return false
            }
            is BackendResult.Answered -> Unit
        }
        // The scope changed while the request was in flight: its answer is for an installation that's gone.
        if (store.read { it.installationId } != snapshot.installationId) return true
        val response = result.response
        return when (response.status) {
            in 200..299 -> accepted(snapshot, response.status)
            409 -> conflict(response, startedIn)
            400 -> refused(snapshot, response, startedIn)
            404 -> notFound(snapshot, startedIn)
            in 300..399 -> {
                // A redirect is never followed, so the secret stays with the configured host.
                reporter.report(ErrorCode.REQUEST_REFUSED, "The service redirected the request; check the base URL")
                stop(Stop.UNTIL_INITIALIZE, startedIn)
                false
            }
            // Identity refusals were handled in put(), so this one came from something in between, such as a proxy or firewall.
            401, 403 -> {
                reporter.report(ErrorCode.ACCESS_DENIED, "The service answered ${response.status} without an identity error; check for a proxy or firewall in between. The SDK sends again later")
                scheduleCatchUp(null)
                false
            }
            else -> {
                reporter.report(ErrorCode.SERVER_ERROR, "The service answered ${response.status}; the SDK sends again later")
                scheduleCatchUp(null)
                false
            }
        }
    }

    private fun accepted(snapshot: Snapshot, status: Int): Boolean {
        val token = snapshot.accepted.providerToken
        val previousToken = store.update { state ->
            val previous = state.lastAcceptedToken
            state.accepted = snapshot.accepted
            state.putUnconfirmed = false
            if (token != null) state.lastAcceptedToken = token
            state.record.accept(snapshot.carriedMarks)
            // The backend recreated an installation it had accepted before, so its recipient may lack the record.
            if (status == 201 && snapshot.wasAccepted) state.markWholeRecordDirty()
            arrayOf(previous)
        }?.single()
        if (token != null && previousToken != null && previousToken != token) deviceEvents.tokenRefreshed()
        synchronized(lock) {
            checkInDue = false
            catchUpJob?.cancel()
            catchUpJob = null
            failedCatchUps = 0
        }
        return true
    }

    /** A 409: an older attempt than the stored one. The next snapshot takes the stored revision + 1. */
    private fun conflict(response: HttpResponse, startedIn: Long): Boolean {
        val stored = try {
            JSONObject(response.body).getLong("revision")
        } catch (error: JSONException) {
            reporter.report(ErrorCode.REQUEST_REFUSED, "The service answered 409 without a revision")
            stop(Stop.UNTIL_INITIALIZE, startedIn)
            return false
        }
        store.update { it.revision = maxOf(it.revision, stored) }
        return true
    }

    /** A 400 (`spec/api.md`, *Refusals*): a refused field never blocks the token, permission and check-in for good. */
    private fun refused(snapshot: Snapshot, response: HttpResponse, startedIn: Long): Boolean {
        // Nothing of a refused PUT is stored, so only an earlier unanswered one can have moved the device.
        store.update { it.putUnconfirmed = snapshot.followedUnconfirmed }
        val body = try {
            JSONObject(response.body)
        } catch (error: JSONException) {
            reporter.report(ErrorCode.REQUEST_REFUSED, "The service refused the request")
            stop(Stop.UNTIL_INITIALIZE, startedIn)
            return false
        }
        val keys = body.keys().asSequence().toSet()
        if (APPLICATION_ID in keys) {
            reporter.report(ErrorCode.INVALID_APPLICATION, "The service doesn't know the application id", "applicationId")
            stop(Stop.UNTIL_INITIALIZE, startedIn)
            return false
        }
        val unknown = keys - setOf(EXTERNAL_ID, RECIPIENT, DEVICE_PROPERTIES)
        if (unknown.isNotEmpty()) {
            reporter.report(ErrorCode.REQUEST_REFUSED, "The service refused the request's ${unknown.first()}", unknown.first())
            stop(Stop.UNTIL_INITIALIZE, startedIn)
            return false
        }
        if (RECIPIENT in keys) {
            val named = body.optJSONObject(RECIPIENT)?.keys()?.asSequence()?.toSet().orEmpty()
            val dropped = named intersect snapshot.recipientFields
            if (dropped.isEmpty()) {
                for (field in snapshot.recipientFields.map(Record::apiName)) {
                    reporter.report(ErrorCode.FIELD_REFUSED, "The service refused the recipient data; the $field may be wrong", field)
                }
                reporter.report(ErrorCode.REQUEST_REFUSED, "The service refused the recipient data; the SDK stops until the next initialize")
                stop(Stop.UNTIL_INITIALIZE, startedIn)
                return false
            }
            store.update { state -> dropped.forEach { drop(state, snapshot, it) } }
            for (field in dropped.map(Record::apiName)) reporter.report(ErrorCode.FIELD_REFUSED, "The service refused the $field; it was dropped", field)
        }
        // Dropping a recipient field always changes the next request. A refusal that leaves it the same would
        // only be sent again and again, so when nothing else changes, it stops the sync.
        var changed = RECIPIENT in keys
        var stopUntil = Stop.UNTIL_LOGIN
        if (DEVICE_PROPERTIES in keys) {
            // Properties the app set while the request was in flight weren't refused.
            val unchanged = store.update { state ->
                val refused = state.deviceProperties.toString() == snapshot.accepted.deviceProperties
                if (refused) state.deviceProperties = JSONObject()
                refused && snapshot.accepted.deviceProperties == EMPTY_OBJECT
            } == true
            if (unchanged) stopUntil = Stop.UNTIL_INITIALIZE else changed = true
            reporter.report(ErrorCode.FIELD_REFUSED, "The service refused the device properties; they were dropped", "deviceProperties")
        }
        if (EXTERNAL_ID in keys) {
            // A user change like login's: what was set since belongs to the refused user. A later login wasn't refused.
            val outcome = store.update { state ->
                when {
                    state.externalId != snapshot.externalId -> Revert.SUPERSEDED
                    state.accepted?.externalId == snapshot.externalId -> Revert.SAME_USER
                    else -> {
                        state.externalId = state.accepted?.externalId
                        state.record.clear()
                        Revert.REVERTED
                    }
                }
            }
            if (outcome == Revert.REVERTED) userChanged()
            if (outcome != Revert.SAME_USER) changed = true
            reporter.report(ErrorCode.EXTERNAL_ID_REFUSED, "The service refused the external id; the previous user is kept", "externalId")
        }
        if (!changed) {
            stop(stopUntil, startedIn)
            return false
        }
        return true
    }

    /** What a refused external id did to the stored user. */
    private enum class Revert { REVERTED, SUPERSEDED, SAME_USER }

    /** Drops what the refused snapshot carried for [field], but not what was set again since, by its mark. */
    private fun drop(state: State, snapshot: Snapshot, field: String) {
        when (field) {
            Record.METADATA, Record.TAGS -> {
                val entries = if (field == Record.METADATA) state.record.metadata else state.record.tags
                for ((key, mark) in snapshot.carriedMarks.filterKeys { it.startsWith("$field.") }) {
                    val name = key.removePrefix("$field.")
                    if (entries[name]?.mark == mark) entries.remove(name)
                }
            }
            else -> {
                val mark = snapshot.carriedMarks["${Record.FIELDS}.$field"]
                if (mark != null && state.record.fields[field]?.mark == mark) state.record.fields.remove(field)
                if (field in snapshot.deviceFilledFields) synchronized(lock) { refusedDeviceFields.add(field) }
            }
        }
    }

    /**
     * A 404: the installation exists with another secret, from damaged state or
     * someone who read the id in a log and created it first. One new
     * installation per `initialize`; a second 404 is a setup error.
     */
    private fun notFound(snapshot: Snapshot, startedIn: Long): Boolean {
        val allowed = synchronized(lock) {
            val allowed = newInstallationAllowed
            newInstallationAllowed = false
            allowed
        }
        if (!allowed) {
            reporter.report(ErrorCode.SETUP_ERROR, "The service refused a new installation too; check the base URL")
            stop(Stop.UNTIL_INITIALIZE, startedIn)
            return false
        }
        store.update { state -> if (state.installationId == snapshot.installationId) state.startNewInstallation() }
        queue.remove(queue.pending().filter { it.installationId == snapshot.installationId }.map { it.name })
        return true
    }

    /** One catch-up timer: a 429 waits its Retry-After, anything else 30 s, doubling up to 15 minutes. */
    private fun scheduleCatchUp(waitMillis: Long?) = synchronized(lock) {
        val delayMillis = waitMillis ?: (CATCH_UP_BASE_MILLIS shl failedCatchUps.coerceAtMost(MAX_DOUBLINGS)).coerceAtMost(CATCH_UP_MAX_MILLIS)
        if (waitMillis == null) failedCatchUps++
        catchUpJob?.cancel()
        catchUpJob = scope.launch {
            delay(delayMillis)
            requestSync()
        }
    }

    /** Stops the sync, unless an initialize or login since [startedIn] restarted it already. */
    private fun stop(reason: Stop, startedIn: Long? = null) = synchronized(lock) {
        if (startedIn != null && startedIn != generation) return@synchronized
        stop = reason
        catchUpJob?.cancel()
        catchUpJob = null
    }

    private companion object {
        const val TOKEN_TIMEOUT_MILLIS = 15_000L
        const val IDENTITY_TOKEN_TIMEOUT_MILLIS = 10_000L
        const val CATCH_UP_BASE_MILLIS = 30_000L
        const val CATCH_UP_MAX_MILLIS = 900_000L
        const val MAX_DOUBLINGS = 5
        const val MAX_DEVICE_FIELD_LENGTH = 255
        const val APPLICATION_ID = "application_id"
        const val EXTERNAL_ID = "external_id"
        const val RECIPIENT = "recipient"
        const val DEVICE_PROPERTIES = "device_properties"
        const val EMPTY_OBJECT = "{}"
        val IDENTITY_ERROR_CODES = setOf("identity_mismatch", "identity_token_expired", "identity_token_required", "identity_token_invalid")
    }
}
