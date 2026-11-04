package dk.zaur.plingbuddy.sdk

import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.core.os.UserManagerCompat
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The PlingBuddy SDK: registers this device with PlingBuddy, the notification
 * service Zaur Labs hosts, and keeps it in sync.
 *
 * Call [initialize] at startup, in `Application.onCreate`, then
 * [askForPermission] when the app wants to offer notifications. Every call
 * returns as soon as its change is saved on the device; the SDK sends it
 * itself, again later if the service can't be reached. Nothing throws: errors
 * go to the log (tag `plingbuddy`) and to the [setErrorListener] listener.
 */
object PlingBuddy {
    /** PlingBuddy's production service, the default base URL. */
    const val PRODUCTION_URL = "https://app.plingbuddy.com/"

    /** PlingBuddy's staging service, for trying an app against test data. */
    const val STAGING_URL = "https://staging.plingbuddy.com/"

    private const val TAG = "plingbuddy"

    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
    private val reporter by lazy { ErrorReporter { mainHandler.post(it) } }
    // The SDK must never crash the app: an unexpected error in its own work is logged, by its type only.
    internal val scope by lazy {
        CoroutineScope(
            SupervisorJob() + Dispatchers.Main + CoroutineExceptionHandler { _, error ->
                Log.w(TAG, "Unexpected error in the SDK: ${error.javaClass.simpleName}")
            },
        )
    }

    @Volatile
    private var brain: Brain? = null

    /** Tests replace it to run as another process. */
    internal var isMainProcess: (Context) -> Boolean = ::isMainProcess

    /**
     * Starts the SDK, or applies new values when called again.
     *
     * @param configuration The application id, and optionally the base URL,
     *   foreground presentation, the locale switch and an identity token provider.
     * @param externalId The app's signed-in user, as [login] without a token;
     *   null keeps the stored user.
     * @param recipientData Fields of the user's recipient; only fields that
     *   differ from what was set before are sent.
     * @param deviceProperties JSON values about the device, sent in full; null
     *   keeps the stored ones.
     */
    @JvmStatic
    @JvmOverloads
    fun initialize(
        context: Context,
        configuration: Configuration,
        externalId: String? = null,
        recipientData: RecipientData? = null,
        deviceProperties: Map<String, Any?>? = null,
    ) {
        val application = context.applicationContext
        // Application.onCreate runs in every process of the app; only the main one runs the brain.
        if (!isMainProcess(application)) {
            Log.i(TAG, "initialize ignored outside the app's main process")
            return
        }
        val current = brain ?: synchronized(this) { brain ?: createBrain(application).also { brain = it } }
        (application as? Application)?.let(Taps::register)
        current.initialize(configuration, externalId, recipientData, deviceProperties)
    }

    /** The app's signed-in user, with an identity token for them when the application verifies identities. */
    @JvmStatic
    @JvmOverloads
    fun login(externalId: String, identityToken: String? = null) {
        brainOrReport()?.login(externalId, identityToken)
    }

    /** No user any more: a signed-in device moves to a new anonymous recipient. */
    @JvmStatic
    fun logout() {
        brainOrReport()?.logout()
    }

    /** Sets fields of the current user's recipient; an empty string clears a field. */
    @JvmStatic
    fun setRecipientData(recipientData: RecipientData) {
        brainOrReport()?.setRecipientData(recipientData)
    }

    /**
     * Sets which notifications the current user wants: all of them, or only
     * the required ones. It belongs to the user, so the last call from any of
     * their devices sets it. A login from anonymous doesn't send the device's
     * choice, so an existing user keeps theirs; call this again after [login]
     * to apply it.
     */
    @JvmStatic
    fun setNotificationPreference(preference: NotificationPreference) {
        brainOrReport()?.setNotificationPreference(preference)
    }

    /** Sets tags of the current user's recipient: text, numbers or true/false by key. */
    @JvmStatic
    fun setTags(tags: Map<String, Any?>) {
        brainOrReport()?.setTags(tags)
    }

    /** Removes tags of the current user's recipient. */
    @JvmStatic
    fun removeTags(keys: Collection<String>) {
        brainOrReport()?.removeTags(keys)
    }

    /** Replaces the device's properties, JSON values sent in full on every update. */
    @JvmStatic
    fun setDeviceProperties(properties: Map<String, Any?>) {
        brainOrReport()?.setDeviceProperties(properties)
    }

    /**
     * Erases the current user's recipient on the service, with all their
     * devices, notifications and events, for the app's "delete my account".
     * It can't be undone. Once deleted, the device forgets the user and their
     * data, and is anonymous.
     *
     * The deletion is saved on the device and sent until the service answers
     * it for good, also after a relaunch. Calls made meanwhile are applied
     * after it. A signed-in user can only be deleted when the application
     * verifies identities.
     *
     * @return How the first attempt ended: [DeletionOutcome.DELETED],
     *   [DeletionOutcome.PENDING] (the SDK keeps trying) or
     *   [DeletionOutcome.REFUSED] (reported to the error listener).
     */
    suspend fun deleteRecipient(): DeletionOutcome = requestDeletion().await()

    /** [deleteRecipient] without waiting: the deletion is saved before it returns. For the bridge. */
    internal fun requestDeletion(): Deferred<DeletionOutcome> =
        brainOrReport()?.deleteRecipient() ?: CompletableDeferred(DeletionOutcome.REFUSED)

    /**
     * [deleteRecipient] for callers without coroutines; [callback] runs on the
     * main thread. The deletion is saved before this returns, so a call made
     * right after it, such as [logout], is held until the deletion ends.
     */
    @JvmStatic
    fun deleteRecipient(callback: (DeletionOutcome) -> Unit) {
        val outcome = requestDeletion()
        scope.launch { callback(outcome.await()) }
    }

    /**
     * Prompts for notification permission if Android still can, or offers the
     * system Settings when it was denied for good. Answers whether
     * notifications are allowed afterwards.
     */
    suspend fun askForPermission(settingsPrompt: SettingsPrompt? = null): Boolean =
        brainOrReport()?.askForPermission(settingsPrompt) ?: false

    /** [askForPermission] for callers without coroutines; [callback] runs on the main thread. */
    @JvmStatic
    fun askForPermission(settingsPrompt: SettingsPrompt?, callback: (Boolean) -> Unit) {
        scope.launch { callback(askForPermission(settingsPrompt)) }
    }

    /** The notification permission, without prompting. */
    @JvmStatic
    fun permissionStatus(): PermissionStatus = brainOrReport()?.permissionStatus() ?: PermissionStatus.NOT_DETERMINED

    /** The FCM token, only while notifications are allowed. */
    suspend fun pushToken(): String? = brainOrReport()?.pushToken()

    /** [pushToken] for callers without coroutines; [callback] runs on the main thread. */
    @JvmStatic
    fun pushToken(callback: (String?) -> Unit) {
        scope.launch { callback(pushToken()) }
    }

    /** Receives every error the SDK reports, on the main thread; null removes the listener. */
    @JvmStatic
    fun setErrorListener(listener: ((PlingBuddyError) -> Unit)?) {
        reporter.listener = listener
    }

    /**
     * Reports `opened` when [intent] is a tap on one of the SDK's
     * notifications. Activities that get taps through `onNewIntent` without
     * calling `setIntent`, and framework wrappers, call it from there and with
     * the launch intent. Works without [initialize].
     */
    @JvmStatic
    fun handleIntent(context: Context, intent: Intent?) {
        Taps.handleIntent(context.applicationContext, intent)
    }

    private fun brainOrReport(): Brain? = brain ?: run {
        reporter.report(ErrorCode.NOT_INITIALIZED, "Call initialize before using the SDK")
        null
    }

    private fun createBrain(context: Context): Brain {
        val queue = EventQueue(context)
        val platform = AndroidPlatform(context)
        val store = StateStore(stateFile(context), queue, platform::anchor, reporter) { UserManagerCompat.isUserUnlocked(context) }
        val clock = System::currentTimeMillis
        val client = BackendClient(UrlConnectionTransport(BackendClient.DEFAULT_TIMEOUT_MILLIS.toInt()), clock)
        val brain = Brain(store, queue, platform, client, reporter, scope, clock)
        if (!UserManagerCompat.isUserUnlocked(context)) whenUnlocked(context) { brain.storageBecameAvailable() }
        return brain
    }

    /**
     * Runs [action] once the user unlocks the device. An app that runs in
     * direct boot starts before the first unlock, while the state file in
     * credential-encrypted storage can't be read.
     */
    private fun whenUnlocked(context: Context, action: () -> Unit) {
        val done = AtomicBoolean(false)
        lateinit var receiver: BroadcastReceiver
        val runOnce = {
            if (done.compareAndSet(false, true)) {
                context.unregisterReceiver(receiver)
                action()
            }
        }
        receiver = object : BroadcastReceiver() {
            override fun onReceive(receiverContext: Context, intent: Intent) = runOnce()
        }
        // ACTION_USER_UNLOCKED is a system broadcast, which reaches a receiver that isn't exported.
        ContextCompat.registerReceiver(context, receiver, IntentFilter(Intent.ACTION_USER_UNLOCKED), ContextCompat.RECEIVER_NOT_EXPORTED)
        // An unlock between the caller's check and the registration was never broadcast to it.
        if (UserManagerCompat.isUserUnlocked(context)) runOnce()
    }

    /** Forgets the brain, for this module's own tests. */
    internal fun reset() {
        brain = null
        reporter.listener = null
        isMainProcess = ::isMainProcess
    }
}

/** The bridge's operations, forwarded to [PlingBuddy]. */
internal class PlingBuddyBridgeTarget(private val context: Context) : BridgeTarget {
    override fun initialize(configuration: Configuration, externalId: String?, recipientData: RecipientData?, deviceProperties: Map<String, Any?>?) =
        PlingBuddy.initialize(context, configuration, externalId, recipientData, deviceProperties)

    override fun login(externalId: String, identityToken: String?) = PlingBuddy.login(externalId, identityToken)
    override fun logout() = PlingBuddy.logout()
    override fun setRecipientData(recipientData: RecipientData) = PlingBuddy.setRecipientData(recipientData)
    override fun setNotificationPreference(preference: NotificationPreference) = PlingBuddy.setNotificationPreference(preference)
    override fun setTags(tags: Map<String, Any?>) = PlingBuddy.setTags(tags)
    override fun removeTags(keys: List<String>) = PlingBuddy.removeTags(keys)
    override fun setDeviceProperties(properties: Map<String, Any?>) = PlingBuddy.setDeviceProperties(properties)
    override fun deleteRecipient() = PlingBuddy.requestDeletion()
    override suspend fun askForPermission(settingsPrompt: SettingsPrompt?) = PlingBuddy.askForPermission(settingsPrompt)
    override fun permissionStatus() = PlingBuddy.permissionStatus()
    override suspend fun pushToken() = PlingBuddy.pushToken()
    override fun setErrorListener(listener: ((PlingBuddyError) -> Unit)?) = PlingBuddy.setErrorListener(listener)
}
