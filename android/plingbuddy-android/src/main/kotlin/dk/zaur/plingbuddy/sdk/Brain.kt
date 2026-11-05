package dk.zaur.plingbuddy.sdk

import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * The SDK's brain behind [PlingBuddy]: the operations of `spec/api.md` on the
 * desired state, the sync engine and the event sender. One per process.
 *
 * Every operation returns as soon as its change is saved on the device, never
 * after a network call (except [deleteRecipient], which waits for its first
 * attempt), and never throws: errors go to the [ErrorReporter].
 */
internal class Brain(
    private val store: StateStore,
    queue: EventQueue,
    private val platform: DevicePlatform,
    client: BackendClient,
    private val reporter: ErrorReporter,
    scope: CoroutineScope,
    clock: () -> Long,
) {
    private val deviceEvents = DeviceEvents(store, queue, clock)
    private val events = QueuedEventSender(store, queue, client, scope, reporter)
    private val engine = SyncEngine(store, queue, client, platform, scope, reporter, events, deviceEvents)
    private val lifecycleStarted = AtomicBoolean(false)

    @Volatile
    private var initialized = false

    /**
     * Every change to the state runs while holding it, one at a time, so the
     * replay below never races a call from another thread: a call made during
     * the replay waits for it, then queues or runs. Held only for local work
     * (the state file), never across the network.
     */
    private val operationLock = ReentrantLock()

    /**
     * The calls waiting for an `initialize` that met an unreadable state, that
     * `initialize` first, each with the values it validated: replayed in order
     * once the state can be read, null while nothing waits. Each answers false
     * when the state still can't be read. Guarded by [operationLock].
     */
    private var deferredCalls: MutableList<() -> Boolean>? = null

    /**
     * The calls made while a deletion of the recipient is pending, applied in
     * order once it ends, deleted or refused; null while none is pending.
     * Nothing may reach the backend under the installation after the delete,
     * so none of them may change the state before then. Guarded by
     * [operationLock], so a call can't slip in between the deletion ending
     * and the calls held before it.
     */
    private var heldCalls: MutableList<() -> Unit>? = null

    init {
        engine.endDeletion = ::endDeletion
    }

    /**
     * Applies, in this order, [configuration] (a new scope resets the state),
     * [externalId] (as `login` without a token; null keeps the stored user),
     * [recipientData] (marking only what changed) and [deviceProperties].
     */
    fun initialize(
        configuration: Configuration,
        externalId: String?,
        recipientData: RecipientData?,
        deviceProperties: Map<String, Any?>?,
    ) {
        val applicationId: String
        val baseUrl: String
        try {
            applicationId = DataRules.applicationId(configuration.applicationId)
            baseUrl = DataRules.baseUrl(configuration.baseUrl)
        } catch (invalid: InvalidArgument) {
            reporter.report(invalid)
            return
        }
        val validExternalId = externalId?.let { checked { DataRules.externalId(it) } }
        val validRecipientData = recipientData?.let { checked { ValidRecipientData.from(it) } }
        val validProperties = deviceProperties?.let { checked { DataRules.jsonObject("deviceProperties", it) } }
        val initializeCall = { applyInitialize(configuration, applicationId, baseUrl, validExternalId, validRecipientData, validProperties) }
        operationLock.withLock {
            // Behind the calls that are already waiting, which were made before it.
            val calls = deferredCalls ?: mutableListOf<() -> Boolean>().also { deferredCalls = it }
            calls += initializeCall
            // Only now, inside the lock: a call that sees it initialized waits for this initialize instead of
            // running on a state that isn't loaded yet.
            initialized = true
            replayDeferredCalls()
        }
    }

    /** Answers false, changing nothing, when the state can't be read yet. */
    private fun applyInitialize(
        configuration: Configuration,
        applicationId: String,
        baseUrl: String,
        validExternalId: String?,
        validRecipientData: ValidRecipientData?,
        validProperties: JSONObject?,
    ): Boolean {
        if (store.load() == StateStore.LoadResult.UNAVAILABLE) {
            // Never written over: the user's unlock, or the next initialize, loads it again.
            Log.i(TAG, "The SDK's state can't be read yet; nothing is sent until it can")
            return false
        }
        // A deletion an earlier process saved holds the calls after it too.
        if (heldCalls == null && store.read { it.deletion != null } == true) heldCalls = mutableListOf()
        heldCalls?.let { held ->
            // The deletion goes under the stored scope and user, so only that scope's configuration applies now:
            // another scope's identity token provider would give tokens for another backend.
            val sameScope = store.read { it.applicationId == applicationId && it.baseUrl == baseUrl } == true
            if (sameScope) {
                engine.identityTokenProvider = configuration.identityTokenProvider
                store.update { state ->
                    state.showNotificationsInForeground = configuration.showNotificationsInForeground
                    state.fetchLocaleAndTimezone = configuration.fetchLocaleAndTimezone
                }
            }
            held += { applyInitialize(configuration, applicationId, baseUrl, validExternalId, validRecipientData, validProperties) }
            engine.initialized()
            startLifecycle()
            return true
        }
        engine.identityTokenProvider = configuration.identityTokenProvider
        val before = store.read { listOf(it.applicationId, it.baseUrl, it.externalId) }
        val after = store.updateInScope(applicationId, baseUrl) { state ->
            state.showNotificationsInForeground = configuration.showNotificationsInForeground
            state.fetchLocaleAndTimezone = configuration.fetchLocaleAndTimezone
            validExternalId?.let(state::logIn)
            validRecipientData?.let { state.setRecipientData(it, onlyChanged = true) }
            validProperties?.let { state.deviceProperties = it }
            if (validExternalId != null || validRecipientData != null || validProperties != null) state.awaitingForeground = false
            listOf(state.applicationId, state.baseUrl, state.externalId)
        } ?: return true
        if (before != after) engine.userChanged()
        engine.initialized()
        startLifecycle()
        return true
    }

    private fun startLifecycle() {
        if (lifecycleStarted.compareAndSet(false, true)) platform.startLifecycle(::onForeground, ::onBackground)
    }

    /**
     * The user unlocked the device, so the state can be read: replays the
     * calls that met it unreadable, or else syncs what it now finds.
     */
    fun storageBecameAvailable() {
        if (!initialized) return
        operationLock.withLock {
            if (deferredCalls != null) {
                replayDeferredCalls()
            } else if (store.load() == StateStore.LoadResult.LOADED) {
                engine.requestSync()
            }
        }
    }

    /**
     * Runs the deferred calls in order, with [operationLock] held. One that
     * still can't read the state stops the replay and keeps itself and the
     * rest for later; when all have run, nothing waits any more.
     */
    private fun replayDeferredCalls() {
        val calls = deferredCalls ?: return
        while (calls.isNotEmpty()) {
            if (!calls.first()()) return
            calls.removeAt(0)
        }
        deferredCalls = null
    }

    /** Runs [change] now, or after the deferred calls while there are any, or once a pending deletion ends. */
    private fun runOrDefer(change: () -> Unit) = operationLock.withLock {
        val calls = deferredCalls
        if (calls != null) calls += { runOrHold(change); true } else runOrHold(change)
    }

    /** With [operationLock] held. */
    private fun runOrHold(change: () -> Unit) {
        val held = heldCalls
        if (held != null) held += change else change()
    }

    /**
     * Ends a pending deletion with [end], which changes the state, answers
     * the callers and answers whether the deletion ended; only then are the
     * calls held meanwhile applied, in order. All of it
     * under [operationLock], the lock `deleteRecipient` saves a deletion
     * under, so a new deletion can't be saved in between and lose its held
     * calls or get this one's answer.
     */
    private fun endDeletion(end: () -> Boolean): Boolean = operationLock.withLock {
        if (!end()) return@withLock false
        val calls = heldCalls ?: return@withLock true
        heldCalls = null
        calls.forEach { it() }
        true
    }

    fun login(externalId: String, identityToken: String?) {
        if (!isInitialized()) return
        val valid = checked { DataRules.externalId(externalId) } ?: return
        val validToken = identityToken?.let { checked { DataRules.identityToken(it) } ?: return }
        runOrDefer {
            val changed = store.update { state ->
                val before = state.externalId
                state.logIn(valid)
                if (before != valid) state.awaitingForeground = false
                before != valid
            }
            if (changed != null) {
                if (changed) engine.userChanged()
                engine.loggedIn(valid, validToken)
            }
        }
    }

    fun logout() {
        if (!isInitialized()) return
        runOrDefer {
            val changed = store.update { state -> state.logOut().also { if (it) state.awaitingForeground = false } }
            if (changed == true) engine.loggedOut()
        }
    }

    fun setRecipientData(recipientData: RecipientData) {
        if (!isInitialized()) return
        val valid = checked { ValidRecipientData.from(recipientData) } ?: return
        runOrDefer {
            store.update { state ->
                state.setRecipientData(valid, onlyChanged = false)
                state.awaitingForeground = false
            }
            engine.requestSync()
        }
    }

    fun setNotificationPreference(preference: NotificationPreference) =
        setRecipientData(RecipientData(notificationPreference = preference))

    fun setTags(tags: Map<String, Any?>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.tags(tags) } ?: return
        runOrDefer {
            val stored = checked {
                store.update { state ->
                    state.setTags(valid)
                    state.awaitingForeground = false
                } ?: Unit
            }
            if (stored != null) engine.requestSync()
        }
    }

    fun removeTags(keys: Collection<String>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.tagKeys(keys) } ?: return
        runOrDefer {
            store.update { state ->
                state.removeTags(valid)
                state.awaitingForeground = false
            }
            engine.requestSync()
        }
    }

    fun setDeviceProperties(properties: Map<String, Any?>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.jsonObject("deviceProperties", properties) } ?: return
        runOrDefer {
            store.update { state ->
                state.deviceProperties = valid
                state.awaitingForeground = false
            }
            engine.requestSync()
        }
    }

    /**
     * Erases the current user's recipient on the backend, with all their
     * devices and history, then forgets the user on the device (`spec/api.md`,
     * *`deleteRecipient()`*). The pending deletion is saved before this
     * returns, so it's sent until the backend answers it for good, also after
     * a relaunch, and calls made after this one are held until it ends.
     * Answers the outcome of the first attempt, to await; a call while a
     * deletion is pending joins it.
     */
    fun deleteRecipient(): Deferred<DeletionOutcome> {
        if (!isInitialized()) return CompletableDeferred(DeletionOutcome.REFUSED)
        return operationLock.withLock {
            val calls = deferredCalls
            if (calls != null) {
                // The state can't be read yet: it's saved and sent once it can.
                calls += {
                    requestDeletion()
                    true
                }
                CompletableDeferred(DeletionOutcome.PENDING)
            } else {
                requestDeletion() ?: CompletableDeferred(DeletionOutcome.REFUSED)
            }
        }
    }

    /**
     * With [operationLock] held: saves a deletion of the current user unless
     * one is pending, and holds the calls after it. Null without a state.
     */
    private fun requestDeletion(): Deferred<DeletionOutcome>? {
        store.update { state -> if (state.deletion == null) state.deletion = PendingDeletion(state.externalId) } ?: return null
        if (heldCalls == null) heldCalls = mutableListOf()
        return engine.deletionRequested()
    }

    /** Prompts, or offers the system Settings; answers whether notifications are allowed afterwards. */
    suspend fun askForPermission(settingsPrompt: SettingsPrompt?): Boolean {
        if (!isInitialized()) return false
        val status = try {
            platform.askForPermission(settingsPrompt)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            reporter.report(ErrorCode.PERMISSION_ERROR, "Asking for notification permission failed: ${error.javaClass.simpleName}")
            platform.permissionStatus()
        }
        engine.requestSync()
        return status.isAllowed
    }

    fun permissionStatus(): PermissionStatus {
        if (!isInitialized()) return PermissionStatus.NOT_DETERMINED
        return platform.permissionStatus()
    }

    /** The push token, only while notifications are allowed. */
    suspend fun pushToken(): String? {
        if (!isInitialized()) return null
        if (!platform.permissionStatus().isAllowed) return null
        return engine.fetchToken()
    }

    private fun onForeground() {
        deviceEvents.appOpened()
        engine.foreground()
    }

    private fun onBackground() = Unit

    private fun isInitialized(): Boolean {
        if (!initialized) reporter.report(ErrorCode.NOT_INITIALIZED, "Call initialize before using the SDK")
        return initialized
    }

    /** Runs [block], reporting the data rule it breaks instead of throwing; null then. */
    private inline fun <T : Any> checked(block: () -> T): T? = try {
        block()
    } catch (invalid: InvalidArgument) {
        reporter.report(invalid)
        null
    }

    private companion object {
        const val TAG = "plingbuddy"
    }
}
