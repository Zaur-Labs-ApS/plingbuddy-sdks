package dk.zaur.notification_backend

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry

/** NotificationBackendPlugin */
class NotificationBackendPlugin :
    FlutterPlugin,
    MethodCallHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    private var activityBinding: ActivityPluginBinding? = null
    private val activity: Activity? get() = activityBinding?.activity

    private val mainHandler = Handler(Looper.getMainLooper())

    /// Callers waiting for the system permission dialog to be answered.
    private val pendingPermissionRequests = mutableListOf<(Boolean) -> Unit>()

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "notification_backend")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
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
            else -> result.notImplemented()
        }
    }

    /// Prompts for permission if Android still allows it. If the user has permanently
    /// denied it, shows a dialog offering to open the app's notification settings.
    /// Calls back with the FCM token when notifications are enabled, otherwise null.
    private fun askForPermission(settingsPrompt: SettingsPrompt, callback: (String?) -> Unit) {
        if (notificationsEnabled()) {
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

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && (requestInFlight || canRequestPermission(activity))) {
            requestPermission(activity) { granted ->
                if (granted) fetchToken(callback) else callback(null)
            }
            return
        }

        // Below Android 13 notifications are on by default, so they were switched off
        // in Settings; on 13+ the system won't show its prompt again. Either way the
        // user has to go to Settings, and the resume check picks up the token after.
        showSettingsPrompt(activity, settingsPrompt) { callback(null) }
    }

    /// Calls back with the FCM token if notifications are enabled, without ever prompting.
    private fun getToken(callback: (String?) -> Unit) {
        if (notificationsEnabled()) fetchToken(callback) else callback(null)
    }

    private fun notificationsEnabled(): Boolean =
        NotificationManagerCompat.from(context).areNotificationsEnabled()

    /// Android silently denies requests once the user has declined twice, so only ask
    /// when we never have, or when Android says a rationale is appropriate (declined once).
    private fun canRequestPermission(activity: Activity): Boolean {
        val hasAskedBefore = preferences().getBoolean(HAS_REQUESTED_PERMISSION_KEY, false)
        return !hasAskedBefore ||
            ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.POST_NOTIFICATIONS)
    }

    private fun requestPermission(activity: Activity, callback: (Boolean) -> Unit) {
        pendingPermissionRequests.add(callback)
        // A dialog is already up; its answer resolves this request too.
        if (pendingPermissionRequests.size > 1) return

        preferences().edit().putBoolean(HAS_REQUESTED_PERMISSION_KEY, true).apply()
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

        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        completePermissionRequests(granted)
        return true
    }

    private fun completePermissionRequests(granted: Boolean) {
        val requests = pendingPermissionRequests.toList()
        pendingPermissionRequests.clear()
        requests.forEach { it(granted) }
    }

    private fun fetchToken(callback: (String?) -> Unit) {
        val messaging = try {
            FirebaseMessaging.getInstance()
        } catch (e: IllegalStateException) {
            Log.e(TAG, "Firebase is not initialized; add google-services.json to the app", e)
            callback(null)
            return
        }

        // Only the first of the token or the timeout gets to answer.
        var completed = false
        val complete = { token: String? ->
            if (!completed) {
                completed = true
                callback(token)
            }
        }

        // FCM neither succeeds nor fails while it can't reach Google's servers
        // (offline device, no Play Services), so give up after a while.
        val timeout = Runnable {
            if (!completed) Log.w(TAG, "Timed out waiting for an FCM token")
            complete(null)
        }
        mainHandler.postDelayed(timeout, TOKEN_REQUEST_TIMEOUT_MS)

        messaging.token.addOnCompleteListener { task ->
            mainHandler.removeCallbacks(timeout)
            if (task.isSuccessful) {
                complete(task.result)
            } else {
                Log.e(TAG, "Failed to fetch FCM token", task.exception)
                complete(null)
            }
        }
    }

    /// Shows a dialog explaining that notifications are off, and opens Settings
    /// if the user chooses to. Calls back once the dialog has been dismissed.
    private fun showSettingsPrompt(activity: Activity, prompt: SettingsPrompt, onDismiss: () -> Unit) {
        AlertDialog.Builder(activity)
            .setTitle(prompt.title)
            .setMessage(prompt.message)
            .setNegativeButton(prompt.cancelButton, null)
            .setPositiveButton(prompt.openSettingsButton) { _, _ -> openNotificationSettings(activity) }
            .setOnDismissListener { onDismiss() }
            .show()
    }

    private fun openNotificationSettings(activity: Activity) {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData(Uri.fromParts("package", activity.packageName, null))
        }
        activity.startActivity(intent)
    }

    private fun preferences() =
        context.getSharedPreferences(PREFERENCES_NAME, Context.MODE_PRIVATE)

    // MARK: - ActivityAware

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        // The dialog's answer will never reach us, so don't leave Dart waiting.
        completePermissionRequests(false)
    }

    private companion object {
        const val TAG = "notification_backend"
        const val PERMISSION_REQUEST_CODE = 0x4E42
        const val TOKEN_REQUEST_TIMEOUT_MS = 15_000L
        const val PREFERENCES_NAME = "notification_backend"
        const val HAS_REQUESTED_PERMISSION_KEY = "has_requested_notification_permission"
    }
}

/// Text for the dialog shown when notifications were previously denied.
private data class SettingsPrompt(
    val title: String,
    val message: String,
    val openSettingsButton: String,
    val cancelButton: String,
)
