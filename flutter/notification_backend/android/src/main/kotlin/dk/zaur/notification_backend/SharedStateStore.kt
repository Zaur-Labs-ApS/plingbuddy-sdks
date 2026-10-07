package dk.zaur.notification_backend

import android.content.Context
import android.util.Log

/**
 * What the native side needs to report to the notification service without a
 * Flutter engine, for example from the messaging service while the app isn't
 * running: the application, the service's URL and the device's subscription.
 *
 * @property baseUrl The service's root URL, with a trailing slash.
 */
internal data class SharedState(
    val applicationId: String,
    val baseUrl: String,
    val subscriptionId: String,
)

/**
 * Keeps the [SharedState] Dart sends through `shareState` in its own
 * SharedPreferences file, so Kotlin code running without Flutter can read it.
 * Dart's own storage is the source of truth; this is a copy it keeps current.
 *
 * @param context Any context; only its application's preferences are used.
 */
internal class SharedStateStore(context: Context) {
    private val preferences = context.getSharedPreferences(PREFERENCES_NAME, Context.MODE_PRIVATE)

    /** Returns the stored state, or null if there's none or it's incomplete. */
    fun read(): SharedState? {
        val applicationId = preferences.getString(APPLICATION_ID_KEY, null) ?: return null
        val baseUrl = preferences.getString(BASE_URL_KEY, null) ?: return null
        val subscriptionId = preferences.getString(SUBSCRIPTION_ID_KEY, null) ?: return null
        return SharedState(applicationId, baseUrl, subscriptionId)
    }

    /**
     * Stores [state], or removes the stored state if it's null, for example
     * when the device has no subscription. Returns false if it couldn't be
     * saved, so the caller can try again later.
     */
    fun write(state: SharedState?): Boolean {
        // One commit applies all three keys at once, so a reader never sees
        // a new application id with an old subscription id.
        val editor = preferences.edit()
        if (state == null) {
            editor.clear()
        } else {
            editor
                .putString(APPLICATION_ID_KEY, state.applicationId)
                .putString(BASE_URL_KEY, state.baseUrl)
                .putString(SUBSCRIPTION_ID_KEY, state.subscriptionId)
        }
        // commit, not apply: the messaging service may run in a fresh process
        // right after this one is killed, and must find what was written.
        val saved = editor.commit()
        if (!saved) Log.w(TAG, "Could not save the shared state")
        return saved
    }

    private companion object {
        const val TAG = "notification_backend"
        const val PREFERENCES_NAME = "notification_backend_shared_state"
        const val APPLICATION_ID_KEY = "application_id"
        const val BASE_URL_KEY = "base_url"
        const val SUBSCRIPTION_ID_KEY = "subscription_id"
    }
}
