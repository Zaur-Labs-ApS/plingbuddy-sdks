package dk.zaur.plingbuddy.sdk

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import kotlinx.coroutines.CompletableDeferred

/**
 * Asks for notification permission through [PlingBuddyPermissionActivity],
 * so neither apps nor framework wrappers forward permission results, and no
 * current activity is needed. Concurrent calls share one prompt or dialog.
 */
internal object PermissionPrompter {
    private const val TAG = "plingbuddy"

    // An activity started while the app is in the background never appears.
    private const val START_TIMEOUT_MILLIS = 3_000L

    private val lock = Any()
    private var pending: CompletableDeferred<Unit>? = null
    private var started = false
    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * Prompts if Android still can, or offers the system Settings, and answers
     * the permission afterwards. Once notifications are enabled, it creates
     * the SDK's channel, so users see it in Settings before the first push;
     * never before, since for an app targeting 12L or lower creating the
     * first channel makes Android prompt on its own.
     */
    suspend fun ask(context: Context, settingsPrompt: SettingsPrompt?): PermissionStatus {
        if (!NotificationPermission.areEnabled(context)) {
            val prompt = synchronized(lock) {
                pending ?: CompletableDeferred<Unit>().also { created ->
                    pending = created
                    started = false
                    mainHandler.post { start(context, settingsPrompt) }
                }
            }
            prompt.await()
        }
        if (NotificationPermission.areEnabled(context)) ensureNotificationChannel(context)
        return NotificationPermission.status(context)
    }

    fun activityStarted() = synchronized(lock) { started = true }

    fun finished() {
        val prompt = synchronized(lock) { pending.also { pending = null } }
        prompt?.complete(Unit)
    }

    private fun start(context: Context, settingsPrompt: SettingsPrompt?) {
        val intent = Intent(context, PlingBuddyPermissionActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra(PlingBuddyPermissionActivity.EXTRA_TITLE, settingsPrompt?.title)
            .putExtra(PlingBuddyPermissionActivity.EXTRA_MESSAGE, settingsPrompt?.message)
            .putExtra(PlingBuddyPermissionActivity.EXTRA_OPEN_BUTTON, settingsPrompt?.openButton)
            .putExtra(PlingBuddyPermissionActivity.EXTRA_CANCEL_BUTTON, settingsPrompt?.cancelButton)
        try {
            context.startActivity(intent)
        } catch (error: RuntimeException) {
            Log.w(TAG, "Could not show the permission prompt: ${error.javaClass.simpleName}")
            finished()
            return
        }
        // Only this prompt's own timeout may answer its callers, never a later prompt's.
        val prompt = synchronized(lock) { pending }
        mainHandler.postDelayed({ if (synchronized(lock) { pending === prompt && !started }) finished() }, START_TIMEOUT_MILLIS)
    }
}

/**
 * A transparent activity that shows the system's notification permission
 * prompt or, once Android won't prompt any more, a dialog offering the app's
 * notification settings. It receives the permission result itself, keeps a
 * pending request across a rotation, and is never exported.
 */
class PlingBuddyPermissionActivity : Activity() {
    private var requesting = false
    private var dialog: AlertDialog? = null

    @SuppressLint("InlinedApi")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        PermissionPrompter.activityStarted()
        if (savedInstanceState?.getBoolean(KEY_REQUESTING) == true) {
            // The system prompt survives the rotation and answers this activity.
            requesting = true
            return
        }
        if (NotificationPermission.areEnabled(this)) {
            finish()
            return
        }
        val canPrompt = NotificationPermission.hasRuntimePermission(this) &&
            (!NotificationPermission.wasRequested(this) || shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS))
        if (canPrompt) {
            requesting = true
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_CODE)
        } else {
            showSettingsDialog()
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(KEY_REQUESTING, requesting)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (requestCode != REQUEST_CODE) return
        // An empty result means the request was cancelled, not answered.
        if (grantResults.isNotEmpty()) NotificationPermission.rememberRequested(this)
        requesting = false
        finish()
    }

    override fun onDestroy() {
        dialog?.setOnDismissListener(null)
        dialog?.dismiss()
        dialog = null
        super.onDestroy()
        // A rotation recreates the activity; only a real finish answers the caller.
        if (isFinishing) PermissionPrompter.finished()
    }

    private fun showSettingsDialog() {
        val created = AlertDialog.Builder(this, settingsDialogTheme(resources.configuration))
            .setTitle(intent.getStringExtra(EXTRA_TITLE) ?: DEFAULT_TITLE)
            .setMessage(intent.getStringExtra(EXTRA_MESSAGE) ?: DEFAULT_MESSAGE)
            .setNegativeButton(intent.getStringExtra(EXTRA_CANCEL_BUTTON) ?: DEFAULT_CANCEL_BUTTON, null)
            .setPositiveButton(intent.getStringExtra(EXTRA_OPEN_BUTTON) ?: DEFAULT_OPEN_BUTTON) { _, _ -> openNotificationSettings() }
            .create()
        created.setOnDismissListener { finish() }
        dialog = created
        created.show()
    }

    /** Opens the app's notification settings, or its details screen where those aren't available. */
    private fun openNotificationSettings() {
        val appDetails = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).setData(Uri.fromParts("package", packageName, null))
        val intents = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            listOf(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName), appDetails)
        } else {
            listOf(appDetails)
        }
        for (settingsIntent in intents) {
            try {
                startActivity(settingsIntent)
                return
            } catch (error: ActivityNotFoundException) {
                Log.w(TAG, "No activity handles ${settingsIntent.action}")
            }
        }
    }

    internal companion object {
        const val EXTRA_TITLE = "dk.zaur.plingbuddy.sdk.settings_title"
        const val EXTRA_MESSAGE = "dk.zaur.plingbuddy.sdk.settings_message"
        const val EXTRA_OPEN_BUTTON = "dk.zaur.plingbuddy.sdk.settings_open_button"
        const val EXTRA_CANCEL_BUTTON = "dk.zaur.plingbuddy.sdk.settings_cancel_button"

        // The iOS SDK has the same default texts; keep them in step.
        const val DEFAULT_TITLE = "Notifications are turned off"
        const val DEFAULT_MESSAGE = "To receive notifications, open Settings and allow notifications for this app."
        const val DEFAULT_OPEN_BUTTON = "Open Settings"
        const val DEFAULT_CANCEL_BUTTON = "Not now"

        private const val TAG = "plingbuddy"
        private const val REQUEST_CODE = 0x4E42
        private const val KEY_REQUESTING = "requesting"
    }
}

/**
 * The theme for the Settings dialog: the device's own alert dialog style, dark
 * or light to match the system, rather than the host app's theme.
 */
internal fun settingsDialogTheme(configuration: Configuration): Int {
    val nightMode = configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
    return if (nightMode == Configuration.UI_MODE_NIGHT_YES) {
        android.R.style.Theme_DeviceDefault_Dialog_Alert
    } else {
        android.R.style.Theme_DeviceDefault_Light_Dialog_Alert
    }
}
