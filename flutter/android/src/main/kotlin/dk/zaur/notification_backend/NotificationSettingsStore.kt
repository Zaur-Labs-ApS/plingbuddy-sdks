package dk.zaur.notification_backend

import android.content.Context
import android.util.Log

/**
 * Keeps the notification settings Dart passes to `init()` in their own
 * SharedPreferences file, so the messaging service can read them without
 * Flutter. Not in [SharedStateStore]'s file, which is cleared whenever the
 * device has no subscription.
 *
 * @param context Any context; only its application's preferences are used.
 */
internal class NotificationSettingsStore(context: Context) {
    private val preferences = context.getSharedPreferences(PREFERENCES_NAME, Context.MODE_PRIVATE)

    /**
     * Whether notifications are shown while the app is in the foreground, or
     * null if the app didn't choose, which means they are.
     */
    fun showInForeground(): Boolean? =
        if (preferences.contains(SHOW_IN_FOREGROUND_KEY)) preferences.getBoolean(SHOW_IN_FOREGROUND_KEY, true) else null

    /**
     * Stores whether notifications are shown in the foreground, or removes the
     * choice if [show] is null. Returns false if it couldn't be saved.
     */
    fun setShowInForeground(show: Boolean?): Boolean {
        val editor = preferences.edit()
        if (show == null) editor.remove(SHOW_IN_FOREGROUND_KEY) else editor.putBoolean(SHOW_IN_FOREGROUND_KEY, show)
        // commit, not apply: the messaging service may run in a fresh process
        // right after this one is killed, and must find what was written.
        val saved = editor.commit()
        if (!saved) Log.w(TAG, "Could not save the notification settings")
        return saved
    }

    private companion object {
        const val TAG = "notification_backend"
        const val PREFERENCES_NAME = "notification_backend_settings"
        const val SHOW_IN_FOREGROUND_KEY = "show_in_foreground"
    }
}
