package dk.zaur.notification_backend

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONException

/**
 * Remembers the ids of the last [capacity] notifications received, so a copy
 * the backend sends again (it retries a send whose outcome it didn't hear
 * back) isn't shown twice, even after the user dismissed the first.
 *
 * Kept in SharedPreferences. Auto Backup may restore it on another device,
 * which is harmless because notification ids are unique.
 *
 * @param context Any context; only its application's preferences are used.
 * @param capacity How many ids to keep. The oldest is forgotten first.
 */
internal class SeenNotificationIds(
    context: Context,
    private val capacity: Int = DEFAULT_CAPACITY,
) {
    private val preferences = context.getSharedPreferences(PREFERENCES_NAME, Context.MODE_PRIVATE)

    /** Whether [notificationId] was recorded as seen. */
    fun contains(notificationId: String): Boolean = synchronized(lock) { notificationId in load() }

    /** Records [notificationId] as seen. Recording it again changes nothing. */
    fun add(notificationId: String): Unit = synchronized(lock) {
        val ids = load()
        if (notificationId in ids) return

        ids.add(notificationId)
        while (ids.size > capacity) ids.removeAt(0)
        // commit, not apply: the process may be killed right after a push is handled.
        if (!preferences.edit().putString(IDS_KEY, JSONArray(ids).toString()).commit()) {
            Log.w(TAG, "Could not save the seen notification ids")
        }
    }

    private fun load(): MutableList<String> {
        val stored = preferences.getString(IDS_KEY, null) ?: return mutableListOf()
        return try {
            val array = JSONArray(stored)
            MutableList(array.length()) { index -> array.getString(index) }
        } catch (error: JSONException) {
            Log.w(TAG, "Discarding unreadable seen notification ids", error)
            mutableListOf()
        }
    }

    private companion object {
        const val TAG = "notification_backend"
        const val PREFERENCES_NAME = "notification_backend_seen_notifications"
        const val IDS_KEY = "ids"
        const val DEFAULT_CAPACITY = 100

        /**
         * One lock for every instance in the process: they share the same
         * preferences file, so a read-modify-write from two instances at once
         * would otherwise lose an id.
         */
        val lock = Any()
    }
}
