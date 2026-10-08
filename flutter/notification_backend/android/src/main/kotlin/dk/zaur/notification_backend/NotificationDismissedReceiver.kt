package dk.zaur.notification_backend

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import org.json.JSONObject

/**
 * Reports to the backend that the user dismissed one of the SDK's
 * notifications, by swiping it away or clearing all. Android sends the
 * notification's delete intent here; a tap, which also removes it, doesn't.
 *
 * Declared in the plugin's manifest, not exported, so only the SDK's own
 * `PendingIntent` reaches it.
 */
class NotificationDismissedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val event = dismissedEvent(intent, System.currentTimeMillis()) ?: return
        // Keeps the broadcast, and so the process, alive until the event is
        // sent off the main thread; finish() must run on every path.
        val pendingResult = goAsync()
        EventReporter(context).reportInBackground(EventEndpoint.NOTIFICATIONS, event) { pendingResult.finish() }
    }
}

/**
 * The `dismissed` event for the notification [intent] names, at [atMillis], or
 * null if it names none or its id isn't a UUID.
 */
internal fun dismissedEvent(intent: Intent, atMillis: Long): JSONObject? {
    val notificationId = intent.getStringExtra(EXTRA_NOTIFICATION_ID) ?: return null
    return notificationEvent(notificationId, NotificationEventType.DISMISSED, atMillis)
}
