package dk.zaur.plingbuddy.sdk

import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The SDK's brain behind [PlingBuddy]: the operations of `spec/api.md` on the
 * desired state, the sync engine and the event sender. One per process.
 *
 * Every operation returns as soon as its change is saved on the device, never
 * after a network call, and never throws: errors go to the [ErrorReporter].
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
     * The calls waiting for an `initialize` that is running or met an
     * unreadable state, that `initialize` first, each with the values it
     * validated: replayed in order once the state can be read, null while
     * nothing waits. Each answers false when the state still can't be read.
     * Guarded by [deferredLock], as are [replaying] and [drainAgain].
     */
    private var deferredCalls: MutableList<() -> Boolean>? = null
    private var replaying = false
    private var drainAgain = false
    private val deferredLock = Any()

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
        initialized = true
        val initializeCall = { applyInitialize(configuration, applicationId, baseUrl, validExternalId, validRecipientData, validProperties) }
        // Queued even when the state can be read, so calls made earlier come first, and calls made from other
        // threads while it loads queue behind it instead of meeting an unloaded state.
        synchronized(deferredLock) { (deferredCalls ?: mutableListOf<() -> Boolean>().also { deferredCalls = it }).add(initializeCall) }
        replayDeferredCalls()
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
        engine.identityTokenProvider = configuration.identityTokenProvider
        val before = store.read { listOf(it.applicationId, it.baseUrl, it.externalId) }
        val after = store.updateInScope(applicationId, baseUrl) { state ->
            state.showNotificationsInForeground = configuration.showNotificationsInForeground
            state.fetchLocaleAndTimezone = configuration.fetchLocaleAndTimezone
            validExternalId?.let(state::logIn)
            validRecipientData?.let { state.setRecipientData(it, onlyChanged = true) }
            validProperties?.let { state.deviceProperties = it }
            listOf(state.applicationId, state.baseUrl, state.externalId)
        } ?: return true
        if (before != after) engine.userChanged()
        engine.initialized()
        if (lifecycleStarted.compareAndSet(false, true)) platform.startLifecycle(::onForeground, ::onBackground)
        return true
    }

    /**
     * The user unlocked the device, so the state can be read: replays the
     * calls that met it unreadable, or else syncs what it now finds.
     */
    fun storageBecameAvailable() {
        if (!initialized) return
        if (!replayDeferredCalls() && store.load() == StateStore.LoadResult.LOADED) engine.requestSync()
    }

    /**
     * Runs the deferred calls in order, and answers whether there were any. A
     * call is taken off the list only once it ran, so calls made meanwhile,
     * from any thread, queue behind it; one that still can't read the state
     * keeps itself and the rest for later. Only one thread drains at a time.
     */
    private fun replayDeferredCalls(): Boolean {
        synchronized(deferredLock) {
            if (deferredCalls == null) return false
            if (replaying) {
                // The draining thread goes once more, so a state that became readable meanwhile isn't missed.
                drainAgain = true
                return true
            }
            replaying = true
            drainAgain = false
        }
        try {
            while (true) {
                // Stopping and clearing replaying happen in one step, so a call queued after it drains itself.
                val next = synchronized(deferredLock) {
                    deferredCalls?.firstOrNull() ?: run {
                        deferredCalls = null
                        replaying = false
                        null
                    }
                } ?: return true
                val applied = next()
                val stop = synchronized(deferredLock) {
                    when {
                        applied -> deferredCalls?.removeAt(0).let { false }
                        drainAgain -> false.also { drainAgain = false }
                        else -> true.also { replaying = false }
                    }
                }
                if (stop) return true
            }
        } catch (error: Throwable) {
            synchronized(deferredLock) { replaying = false }
            throw error
        }
    }

    /** Keeps [call] for the replay while an `initialize` waits for the state; answers whether it did. */
    private fun deferred(call: () -> Boolean): Boolean = synchronized(deferredLock) {
        deferredCalls?.add(call) != null
    }

    /** Runs [change] now, or after the deferred calls while there are any. */
    private fun runOrDefer(change: () -> Unit) {
        if (!deferred { change(); true }) change()
    }

    fun login(externalId: String, identityToken: String?) {
        if (!isInitialized()) return
        val valid = checked { DataRules.externalId(externalId) } ?: return
        val validToken = identityToken?.let { checked { DataRules.identityToken(it) } ?: return }
        runOrDefer {
            val changed = store.update { state ->
                val before = state.externalId
                state.logIn(valid)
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
        runOrDefer { if (store.update { it.logOut() } == true) engine.loggedOut() }
    }

    fun setRecipientData(recipientData: RecipientData) {
        if (!isInitialized()) return
        val valid = checked { ValidRecipientData.from(recipientData) } ?: return
        runOrDefer {
            store.update { it.setRecipientData(valid, onlyChanged = false) }
            engine.requestSync()
        }
    }

    fun setTags(tags: Map<String, Any?>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.tags(tags) } ?: return
        runOrDefer {
            if (checked { store.update { it.setTags(valid) } ?: Unit } != null) engine.requestSync()
        }
    }

    fun removeTags(keys: Collection<String>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.tagKeys(keys) } ?: return
        runOrDefer {
            store.update { it.removeTags(valid) }
            engine.requestSync()
        }
    }

    fun setDeviceProperties(properties: Map<String, Any?>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.jsonObject("deviceProperties", properties) } ?: return
        runOrDefer {
            store.update { it.deviceProperties = valid }
            engine.requestSync()
        }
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
