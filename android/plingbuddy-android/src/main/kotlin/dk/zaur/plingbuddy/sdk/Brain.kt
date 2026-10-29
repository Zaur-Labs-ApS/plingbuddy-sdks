package dk.zaur.plingbuddy.sdk

import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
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
     * The calls made since an `initialize` met an unreadable state, that
     * `initialize` first, replayed in order once the state can be read; null
     * while it can be read. Guarded by [deferredLock].
     */
    private var deferredCalls: MutableList<() -> Unit>? = null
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
        if (store.load() == StateStore.LoadResult.UNAVAILABLE) {
            // Never written over: the user's unlock, or the next initialize, loads it again.
            Log.i(TAG, "The SDK's state can't be read yet; nothing is sent until it can")
            synchronized(deferredLock) {
                val calls = deferredCalls ?: mutableListOf<() -> Unit>().also { deferredCalls = it }
                calls += { initialize(configuration, externalId, recipientData, deviceProperties) }
            }
            return
        }
        // Calls made before this one, while the state couldn't be read, come first.
        replayDeferredCalls()
        engine.identityTokenProvider = configuration.identityTokenProvider
        val before = store.read { listOf(it.applicationId, it.baseUrl, it.externalId) }
        val after = store.updateInScope(applicationId, baseUrl) { state ->
            state.showNotificationsInForeground = configuration.showNotificationsInForeground
            state.fetchLocaleAndTimezone = configuration.fetchLocaleAndTimezone
            validExternalId?.let(state::logIn)
            validRecipientData?.let { state.setRecipientData(it, onlyChanged = true) }
            validProperties?.let { state.deviceProperties = it }
            listOf(state.applicationId, state.baseUrl, state.externalId)
        } ?: return
        if (before != after) engine.userChanged()
        engine.initialized()
        if (lifecycleStarted.compareAndSet(false, true)) platform.startLifecycle(::onForeground, ::onBackground)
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
     * Runs the deferred calls in order and answers whether there were any. An
     * `initialize` among them that still can't read the state defers itself
     * and the calls after it again.
     */
    private fun replayDeferredCalls(): Boolean {
        val calls = synchronized(deferredLock) { deferredCalls.also { deferredCalls = null } } ?: return false
        calls.forEach { it() }
        return true
    }

    /** Keeps [call] for the replay while an `initialize` waits for the state; answers whether it did. */
    private fun deferred(call: () -> Unit): Boolean = synchronized(deferredLock) {
        deferredCalls?.add(call) != null
    }

    fun login(externalId: String, identityToken: String?) {
        if (!isInitialized()) return
        val valid = checked { DataRules.externalId(externalId) } ?: return
        val validToken = identityToken?.let { checked { DataRules.identityToken(it) } ?: return }
        if (deferred { login(externalId, identityToken) }) return
        val changed = store.update { state ->
            val before = state.externalId
            state.logIn(valid)
            before != valid
        } ?: return
        if (changed) engine.userChanged()
        engine.loggedIn(valid, validToken)
    }

    fun logout() {
        if (!isInitialized() || deferred { logout() }) return
        if (store.update { it.logOut() } != true) return
        engine.loggedOut()
    }

    fun setRecipientData(recipientData: RecipientData) {
        if (!isInitialized()) return
        val valid = checked { ValidRecipientData.from(recipientData) } ?: return
        if (deferred { setRecipientData(recipientData) }) return
        store.update { it.setRecipientData(valid, onlyChanged = false) }
        engine.requestSync()
    }

    fun setTags(tags: Map<String, Any?>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.tags(tags) } ?: return
        if (deferred { setTags(tags) }) return
        checked { store.update { it.setTags(valid) } ?: Unit } ?: return
        engine.requestSync()
    }

    fun removeTags(keys: Collection<String>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.tagKeys(keys) } ?: return
        if (deferred { removeTags(keys) }) return
        store.update { it.removeTags(valid) }
        engine.requestSync()
    }

    fun setDeviceProperties(properties: Map<String, Any?>) {
        if (!isInitialized()) return
        val valid = checked { DataRules.jsonObject("deviceProperties", properties) } ?: return
        if (deferred { setDeviceProperties(properties) }) return
        store.update { it.deviceProperties = valid }
        engine.requestSync()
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
