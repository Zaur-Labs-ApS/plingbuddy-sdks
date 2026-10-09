package dk.zaur.notification_backend

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.LocaleList
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.io.IOException
import java.util.TimeZone
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject

/**
 * The Android side of the `notification_backend` plugin: asks for notification
 * permission, falling back to a dialog that opens Settings once Android won't
 * prompt any more, and hands Dart the FCM token and the OS version. Dart does
 * all talking to the backend, and shares the subscription with the native side
 * through `shareState` ([SharedStateStore]). Dart also adds events to the
 * [EventQueue] and sends what's queued.
 *
 * It also reports to the backend when the app is opened by tapping one of the
 * SDK's notifications.
 *
 * @param backgroundExecutor Runs the event queue's file work off the main
 *   thread; tests run it right away.
 * @param reportExecutor Sends the `opened` event off the main thread; tests run
 *   it right away.
 * @param createEventReporter Creates the reporter for the `opened` event; tests
 *   replace the network.
 * @param createNotificationSettingsStore Creates where `setShowInForeground`
 *   stores the choice; tests make it fail.
 */
class NotificationBackendPlugin internal constructor(
    private val tokenSource: TokenSource,
    private val backgroundExecutor: Executor = eventQueueExecutor,
    private val reportExecutor: Executor = nativeReportExecutor,
    private val createEventReporter: (Context) -> EventReporter = { EventReporter(it) },
    private val createNotificationSettingsStore: (Context) -> NotificationSettingsStore = { NotificationSettingsStore(it) },
) :
    FlutterPlugin,
    MethodCallHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener,
    PluginRegistry.NewIntentListener {

    /** Creates the plugin with FCM as its token source; Flutter registers it this way. */
    constructor() : this(FirebaseTokenSource)

    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private lateinit var sharedStateStore: SharedStateStore
    private lateinit var notificationSettingsStore: NotificationSettingsStore
    private lateinit var eventQueue: EventQueue

    private var activityBinding: ActivityPluginBinding? = null
    private val activity: Activity? get() = activityBinding?.activity

    private val mainHandler = Handler(Looper.getMainLooper())

    /** Callers waiting for the system permission dialog to be answered. */
    private val pendingPermissionRequests = mutableListOf<(Boolean) -> Unit>()

    /** The "notifications are turned off" dialog while it's showing. */
    private var settingsDialog: AlertDialog? = null

    /** Callers waiting for [settingsDialog] to be dismissed. */
    private val pendingSettingsPrompts = mutableListOf<() -> Unit>()

    /** Callers waiting for the token from the FCM request in flight. */
    private val pendingTokenRequests = mutableListOf<(String?) -> Unit>()

    /**
     * Identifies the FCM request in flight, so an answer arriving after its
     * timeout, when its callers were already answered, is ignored.
     */
    private var activeTokenFetch: Any? = null

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext
        sharedStateStore = SharedStateStore(context)
        notificationSettingsStore = createNotificationSettingsStore(context)
        eventQueue = EventQueue(context)
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "notification_backend")
        channel.setMethodCallHandler(this)
    }

    /**
     * Stops answering Dart: the channel is gone, so pending token, permission
     * and Settings dialog callers are dropped without being called, and an open
     * Settings dialog is closed.
     */
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        mainHandler.removeCallbacksAndMessages(null)
        pendingTokenRequests.clear()
        activeTokenFetch = null
        pendingPermissionRequests.clear()
        pendingSettingsPrompts.clear()
        settingsDialog?.let { dialog ->
            // Cleared first, so the dismiss listener doesn't answer anyone.
            settingsDialog = null
            dialog.dismiss()
        }
    }

    override fun onMethodCall(
        call: MethodCall,
        result: Result
    ) {
        when (call.method) {
            "askForPermission" -> {
                val settingsPrompt = SettingsPrompt(
                    title = call.argument<String>("settingsTitle") ?: "Notifications are turned off",
                    message = call.argument<String>("settingsMessage")
                        ?: "To receive notifications, open Settings and allow notifications for this app.",
                    openSettingsButton = call.argument<String>("settingsOpenButton") ?: "Open Settings",
                    cancelButton = call.argument<String>("settingsCancelButton") ?: "Not now",
                )
                askForPermission(settingsPrompt) { result.success(it) }
            }
            "getToken" -> getToken { result.success(it) }
            "getOperatingSystemVersion" -> result.success(Build.VERSION.RELEASE)
            "getLocaleAndTimezone" -> result.success(localeAndTimezone())
            "getPermissionStatus" -> result.success(permissionStatus())
            "shareState" -> shareState(call, result)
            "setShowInForeground" -> setShowInForeground(call, result)
            "queueEvent" -> queueEvent(call, result)
            "pendingEvents" -> inBackground(result) { pendingEvents() }
            "removeEvents" -> {
                val names = call.argument<List<String>>("names").orEmpty()
                inBackground(result) { eventQueue.remove(names) }
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Stores the application, base URL and subscription sent from Dart, so
     * the native side can report to the service without Flutter, or removes
     * them when there's no subscription.
     *
     * Answers an error, changing nothing, if the application id or base URL
     * is missing, and also if the state couldn't be saved. Dart then doesn't
     * count the state as shared and sends it again after its next write.
     */
    private fun shareState(call: MethodCall, result: Result) {
        val applicationId = call.argument<String>("applicationId")
        val baseUrl = call.argument<String>("baseUrl")
        if (applicationId == null || baseUrl == null) {
            result.error("invalid_arguments", "shareState needs an applicationId and a baseUrl", null)
            return
        }
        val state = call.argument<String>("subscriptionId")?.let { SharedState(applicationId, baseUrl, it) }
        if (sharedStateStore.write(state)) {
            result.success(null)
        } else {
            result.error("write_failed", "Could not save the shared state", null)
        }
    }

    /**
     * Stores whether notifications are shown while the app is in the
     * foreground, for the messaging service. A null `show` means the app didn't
     * choose, and they are. Answers an error if it couldn't be saved.
     */
    private fun setShowInForeground(call: MethodCall, result: Result) {
        if (notificationSettingsStore.setShowInForeground(call.argument<Boolean>("show"))) {
            result.success(null)
        } else {
            result.error("write_failed", "Could not save the notification settings", null)
        }
    }

    /**
     * Prompts for permission if Android still allows it. If the user has
     * permanently denied it, shows a dialog offering to open the app's
     * notification settings. Calls back with the FCM token when notifications
     * are enabled, otherwise null.
     *
     * Android 11+ counts dismissing the system prompt (back, or a tap outside
     * it) as a denial and, after two, stops prompting, so a user who never
     * really answered then gets the Settings dialog too. Apps can't tell the
     * two apart.
     *
     * Once notifications are enabled, it also creates the SDK's notification
     * channel, so users can adjust it before the first push arrives.
     */
    private fun askForPermission(settingsPrompt: SettingsPrompt, callback: (String?) -> Unit) {
        if (notificationsEnabled()) {
            ensureNotificationChannel(context)
            fetchToken(callback)
            return
        }

        val activity = activity
        if (activity == null) {
            // Nothing to show a prompt on, e.g. when running in the background.
            callback(null)
            return
        }

        // The system dialog is already up, so wait for its answer rather than
        // mistaking the not-yet-answered request for a permanent denial.
        val requestInFlight = pendingPermissionRequests.isNotEmpty()

        if (hasRuntimePermission() && (requestInFlight || canRequestPermission(activity))) {
            requestPermission(activity) { granted ->
                if (granted) {
                    ensureNotificationChannel(context)
                    fetchToken(callback)
                } else {
                    callback(null)
                }
            }
            return
        }

        // The channel isn't created here: for an app targeting 12L or lower,
        // creating the first one makes Android show its own prompt on top of ours.
        // Without the runtime permission, notifications are on by default, so they
        // were switched off in Settings; with it, the system won't show its prompt
        // again. Either way the user has to go to Settings, and the resume check
        // picks up the token after.
        showSettingsPrompt(activity, settingsPrompt) { callback(null) }
    }

    /**
     * The device's first language as a BCP 47 tag (e.g. `da-DK`), the region
     * of that locale (`DK`, or null when it has none) and the IANA time zone
     * name (e.g. `Europe/Copenhagen`). Dart filters them; the backend reduces
     * the language tag to its language.
     */
    private fun localeAndTimezone(): Map<String, String?> {
        val locale = LocaleList.getDefault()[0]
        return mapOf(
            "language" to locale.toLanguageTag(),
            "country" to locale.country.ifBlank { null },
            "timezone" to TimeZone.getDefault().id,
        )
    }

    /** Calls back with the FCM token if notifications are enabled, without ever prompting. */
    private fun getToken(callback: (String?) -> Unit) {
        if (notificationsEnabled()) fetchToken(callback) else callback(null)
    }

    /**
     * Whether notifications are allowed, by the names of Dart's
     * `NotificationPermission`: `granted`, `notDetermined` while Android 13+
     * can still show its prompt for the first time, otherwise `denied`.
     * Android has no provisional permission.
     *
     * Notifications that were enabled once and are off now read as `denied`,
     * also when the SDK never prompted: Android 13 grants the permission
     * itself to an app updated from 12, and another plugin may have asked.
     * Dart never reports `notDetermined`, so it would miss them being turned
     * off in Settings.
     */
    private fun permissionStatus(): String = when {
        notificationsEnabled() -> {
            rememberNotificationsWereEnabled()
            "granted"
        }
        hasRuntimePermission() && !permissionRequestedMarker().exists() && !notificationsWereEnabledMarker().exists() ->
            "notDetermined"
        else -> "denied"
    }

    private fun notificationsEnabled(): Boolean =
        NotificationManagerCompat.from(context).areNotificationsEnabled()

    /**
     * Whether the app can request `POST_NOTIFICATIONS`. That needs Android 13+
     * and a host app targeting 13+: for an app targeting 12L or lower, Android
     * ignores the request and prompts on its own when the app creates its
     * first notification channel.
     */
    private fun hasRuntimePermission(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.applicationInfo.targetSdkVersion >= Build.VERSION_CODES.TIRAMISU

    /**
     * Android silently denies requests once the user has declined twice, so only ask
     * when we never have, or when Android says a rationale is appropriate (declined once).
     */
    private fun canRequestPermission(activity: Activity): Boolean {
        return !permissionRequestedMarker().exists() ||
            ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.POST_NOTIFICATIONS)
    }

    private fun requestPermission(activity: Activity, callback: (Boolean) -> Unit) {
        pendingPermissionRequests.add(callback)
        // A dialog is already up; its answer resolves this request too.
        if (pendingPermissionRequests.size > 1) return

        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            PERMISSION_REQUEST_CODE,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != PERMISSION_REQUEST_CODE) return false

        // Empty results mean the request was cancelled, e.g. by another
        // request, so the user hasn't answered and may still be asked.
        if (grantResults.isNotEmpty()) rememberPermissionRequested()
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        completePermissionRequests(granted)
        return true
    }

    private fun completePermissionRequests(granted: Boolean) {
        val requests = pendingPermissionRequests.toList()
        pendingPermissionRequests.clear()
        requests.forEach { it(granted) }
    }

    /**
     * Calls back with the push token from [tokenSource], or null if it fails or
     * doesn't answer within [TOKEN_REQUEST_TIMEOUT_MS]. Calls made while a
     * request is in flight wait for that request instead of starting another.
     */
    private fun fetchToken(callback: (String?) -> Unit) {
        pendingTokenRequests.add(callback)
        if (pendingTokenRequests.size > 1) return

        val fetch = Any()
        activeTokenFetch = fetch

        // FCM neither succeeds nor fails while it can't reach Google's servers
        // (offline device, no Play Services), so give up after a while.
        val timeout = Runnable {
            if (activeTokenFetch !== fetch) return@Runnable
            Log.w(TAG, "Timed out waiting for an FCM token")
            completeTokenRequests(null)
        }
        mainHandler.postDelayed(timeout, TOKEN_REQUEST_TIMEOUT_MS)

        tokenSource.fetchToken { token ->
            if (activeTokenFetch !== fetch) return@fetchToken
            mainHandler.removeCallbacks(timeout)
            completeTokenRequests(token)
        }
    }

    private fun completeTokenRequests(token: String?) {
        activeTokenFetch = null
        val requests = pendingTokenRequests.toList()
        pendingTokenRequests.clear()
        requests.forEach { it(token) }
    }

    /**
     * Shows a dialog explaining that notifications are off, and opens Settings
     * if the user chooses to. Calls back once the dialog has been dismissed.
     * While it's showing, further calls wait for the same dialog.
     */
    private fun showSettingsPrompt(activity: Activity, prompt: SettingsPrompt, onDismiss: () -> Unit) {
        pendingSettingsPrompts.add(onDismiss)
        if (settingsDialog != null) return

        val dialog = AlertDialog.Builder(activity, settingsDialogTheme(activity.resources.configuration))
            .setTitle(prompt.title)
            .setMessage(prompt.message)
            .setNegativeButton(prompt.cancelButton, null)
            .setPositiveButton(prompt.openSettingsButton) { _, _ -> openNotificationSettings(activity) }
            .create()
        dialog.setOnDismissListener {
            // A dialog dismissed on detach was already resolved there.
            if (settingsDialog === dialog) completeSettingsPrompts()
        }
        settingsDialog = dialog
        dialog.show()
    }

    /** Closes [settingsDialog], whose window doesn't outlive its activity, and answers its callers. */
    private fun dismissSettingsPrompt() {
        val dialog = settingsDialog ?: return
        completeSettingsPrompts()
        dialog.dismiss()
    }

    private fun completeSettingsPrompts() {
        settingsDialog = null
        val prompts = pendingSettingsPrompts.toList()
        pendingSettingsPrompts.clear()
        prompts.forEach { it() }
    }

    /**
     * Opens the app's notification settings, or its app details screen where
     * those aren't available, e.g. below Android 8 or on devices without them.
     */
    private fun openNotificationSettings(activity: Activity) {
        val appDetails = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
            .setData(Uri.fromParts("package", activity.packageName, null))
        val intents = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            listOf(
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName),
                appDetails,
            )
        } else {
            listOf(appDetails)
        }

        for (intent in intents) {
            try {
                activity.startActivity(intent)
                return
            } catch (error: ActivityNotFoundException) {
                Log.w(TAG, "No activity handles ${intent.action}", error)
            }
        }
    }

    /**
     * Marks that the user answered the permission prompt at least once, which
     * tells "never asked" from "permanently denied" on Android 13+. It's a file
     * in the no-backup directory because Auto Backup would restore a
     * SharedPreferences flag after a reinstall, when the prompt can show again.
     */
    private fun permissionRequestedMarker() = File(context.noBackupFilesDir, PERMISSION_REQUESTED_MARKER)

    private fun rememberPermissionRequested() {
        try {
            permissionRequestedMarker().createNewFile()
        } catch (error: IOException) {
            Log.w(TAG, "Could not record that notification permission was requested", error)
        }
    }

    /**
     * Marks that notifications were enabled at least once, for
     * [permissionStatus]. A file in the no-backup directory, like
     * [permissionRequestedMarker], so a reinstall starts without it.
     */
    private fun notificationsWereEnabledMarker() = File(context.noBackupFilesDir, NOTIFICATIONS_WERE_ENABLED_MARKER)

    private fun rememberNotificationsWereEnabled() {
        val marker = notificationsWereEnabledMarker()
        if (marker.exists()) return
        try {
            marker.createNewFile()
        } catch (error: IOException) {
            Log.w(TAG, "Could not record that notifications were enabled", error)
        }
    }

    // MARK: - ActivityAware

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
        binding.addOnNewIntentListener(this)
        // A tap on a notification while the app wasn't running starts the
        // activity with the tap's intent.
        reportOpened(binding.activity.intent)
    }

    /**
     * A tap on a notification while the app's activity is running: the tap
     * intent's `SINGLE_TOP` flag hands it to the running activity. Returns
     * false, so the app and other plugins still get the intent.
     */
    override fun onNewIntent(intent: Intent): Boolean {
        reportOpened(intent)
        return false
    }

    /**
     * Reports `opened` if [intent] is a tap on one of the SDK's notifications,
     * sent off the main thread.
     */
    private fun reportOpened(intent: Intent?) {
        val notificationId = intent?.getStringExtra(EXTRA_NOTIFICATION_ID) ?: return
        // Removed from the activity's intent, so attaching again after a
        // configuration change, which hands over the same intent, doesn't
        // report the tap twice.
        intent.removeExtra(EXTRA_NOTIFICATION_ID)
        // Reopening the app from Recents after its process was killed replays
        // the intent the activity was first started with: an old tap.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val event = notificationEvent(notificationId, NotificationEventType.OPENED, System.currentTimeMillis()) ?: return
        createEventReporter(context).reportInBackground(EventEndpoint.NOTIFICATIONS, event, reportExecutor)
    }

    /**
     * The activity is being recreated, e.g. on rotation. A system permission
     * dialog survives that and answers the new activity, so pending requests
     * keep waiting. The Settings dialog belongs to the old activity's window,
     * so it's closed and its callers get null; Dart can ask again.
     */
    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding = null
        dismissSettingsPrompt()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        onDetachedFromActivityForConfigChanges()
        // The dialog's answer will never reach us, so don't leave Dart waiting.
        completePermissionRequests(false)
    }

    /**
     * Adds the event Dart sends to the queue and answers its name. Answers an
     * error if the endpoint or event is missing or the event couldn't be saved.
     */
    private fun queueEvent(call: MethodCall, result: Result) {
        val endpoint = EventEndpoint.fromWireName(call.argument<String>("endpoint"))
        val event = call.argument<Map<String, Any?>>("event")
        if (endpoint == null || event == null) {
            result.error("invalid_arguments", "queueEvent needs a known endpoint and an event", null)
            return
        }
        val subscriptionId = call.argument<String>("subscriptionId")
        inBackground(result) {
            eventQueue.add(endpoint, subscriptionId, JSONObject(event))
                ?: throw IOException("Could not queue the event")
        }
    }

    /** The queued events as the channel carries them, oldest first. */
    private fun pendingEvents(): List<Map<String, Any?>> = eventQueue.pending().map { queued ->
        mapOf(
            "name" to queued.name,
            "endpoint" to queued.endpoint.wireName,
            "subscriptionId" to queued.subscriptionId,
            "event" to jsonToValue(queued.event),
        )
    }

    /**
     * Runs [work] on [backgroundExecutor] and answers its result on the main
     * thread, where Flutter expects answers. An exception is answered as a
     * `failed` error: uncaught on that thread, it would end the app's
     * process, and Dart would wait for an answer forever.
     */
    private fun inBackground(result: Result, work: () -> Any?) {
        backgroundExecutor.execute {
            val answer = runCatching(work).onFailure { error -> Log.w(TAG, "Event queue call failed", error) }
            mainHandler.post {
                answer.fold(
                    onSuccess = { value -> result.success(value.takeUnless { it == Unit }) },
                    onFailure = { error -> result.error("failed", error.message, null) },
                )
            }
        }
    }

    private companion object {
        const val TAG = "notification_backend"
        const val PERMISSION_REQUEST_CODE = 0x4E42
        const val TOKEN_REQUEST_TIMEOUT_MS = 15_000L
        const val PERMISSION_REQUESTED_MARKER = "notification_backend_permission_requested"
        const val NOTIFICATIONS_WERE_ENABLED_MARKER = "notification_backend_notifications_were_enabled"

        /**
         * One thread for the whole process, so queue operations from every
         * plugin instance run in the order they were asked for.
         */
        val eventQueueExecutor: Executor by lazy {
            Executors.newSingleThreadExecutor { task -> Thread(task, "notification_backend_events").apply { isDaemon = true } }
        }
    }
}

/** Turns parsed JSON into the maps, lists and values a method channel carries. */
internal fun jsonToValue(json: Any?): Any? = when (json) {
    is JSONObject -> json.keys().asSequence().associateWith { key -> jsonToValue(json.get(key)) }
    is JSONArray -> List(json.length()) { index -> jsonToValue(json.get(index)) }
    JSONObject.NULL -> null
    else -> json
}

/**
 * Fetches this device's push token. Calls back once with the token, or with
 * null if fetching failed, though it may also never call back (FCM doesn't
 * while offline), which the plugin handles with a timeout.
 */
internal fun interface TokenSource {
    fun fetchToken(callback: (String?) -> Unit)
}

/** Fetches the FCM token from Firebase Cloud Messaging. */
internal object FirebaseTokenSource : TokenSource {
    override fun fetchToken(callback: (String?) -> Unit) {
        try {
            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                if (task.isSuccessful) {
                    callback(task.result)
                } else {
                    Log.e(TAG, "Failed to fetch FCM token", task.exception)
                    callback(null)
                }
            }
        } catch (error: Exception) {
            // Typically an IllegalStateException when Firebase isn't initialized.
            Log.e(TAG, "Could not ask Firebase for a token; is google-services.json set up in the app?", error)
            callback(null)
        }
    }

    private const val TAG = "notification_backend"
}

/**
 * Returns the theme for the Settings dialog: the device's own alert dialog
 * style, dark or light to match the system, rather than the host activity's
 * theme, which a Flutter app usually leaves at a bare launch theme.
 */
internal fun settingsDialogTheme(configuration: Configuration): Int {
    val nightMode = configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
    return if (nightMode == Configuration.UI_MODE_NIGHT_YES) {
        android.R.style.Theme_DeviceDefault_Dialog_Alert
    } else {
        android.R.style.Theme_DeviceDefault_Light_Dialog_Alert
    }
}

/** Text for the dialog shown when notifications were previously denied. */
private data class SettingsPrompt(
    val title: String,
    val message: String,
    val openSettingsButton: String,
    val cancelButton: String,
)
