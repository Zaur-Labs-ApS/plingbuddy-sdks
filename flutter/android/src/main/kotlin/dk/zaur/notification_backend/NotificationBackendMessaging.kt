package dk.zaur.notification_backend

import android.content.Context
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import java.util.concurrent.Executor

/**
 * Shows push messages from the notification backend as notifications.
 *
 * The plugin's [NotificationBackendMessagingService] calls it for every FCM
 * message. Android delivers FCM messages to only one messaging service per
 * app, so an app with its own (for example the `firebase_messaging` plugin's)
 * removes ours from its manifest and calls [handleMessage] from its own
 * `onMessageReceived` instead.
 */
object NotificationBackendMessaging {
    /**
     * Shows [message] as a notification, with its picture if it has one, if
     * it's from the notification backend: its `data` has a `notification_id`.
     * Any other message is left alone. A notification id received before isn't
     * shown again, and nothing is shown while notifications or the SDK's
     * channel are turned off, or while the app is in the foreground if the app
     * chose that in `init()`.
     *
     * It also reports to the backend that the notification was received, and
     * whether it was displayed or suppressed. Those events are queued first,
     * so they're sent later if sending them now fails.
     *
     * Blocks while the picture loads, for up to 5 seconds, so call it from a
     * background thread. `onMessageReceived` already runs on one. The events
     * are sent on a thread of the SDK's own, so a slow backend doesn't hold up
     * the next message.
     *
     * @param context Any context, e.g. the messaging service.
     * @param message The message FCM delivered.
     * @return true if the message was the notification backend's: the SDK showed
     *   it, or deliberately didn't (a duplicate, or notifications turned off).
     *   false if it's another sender's, or has no title or body, so the app may
     *   handle it itself.
     */
    @JvmStatic
    fun handleMessage(context: Context, message: RemoteMessage): Boolean = handleMessage(
        message,
        NotificationDisplayer(
            context,
            SeenNotificationIds(context),
            HttpsImageLoader(),
            showInForeground = NotificationSettingsStore(context).showInForeground() ?: true,
            isInForeground = { isAppInForeground(context) },
        ),
        EventReporter(context),
    )

    /**
     * [handleMessage] with the displayer, the reporter and the executor the
     * events are sent on passed in, for tests.
     */
    internal fun handleMessage(
        message: RemoteMessage,
        displayer: NotificationDisplayer,
        reporter: EventReporter,
        sendExecutor: Executor = nativeReportExecutor,
    ): Boolean {
        val pushMessage = PushMessage.from(message) ?: return false
        val notificationId = pushMessage.notificationId
        val events = reporter.startBatch(EventEndpoint.NOTIFICATIONS)
        // Queued before the notification is shown, so it isn't lost if the
        // process is killed while the picture loads. Sent afterwards, together
        // with the outcome, off FCM's thread: FCM delivers one message at a
        // time, so a slow backend would hold up the next notification. If the
        // process ends first, they stay queued for Dart.
        notificationEvent(notificationId, NotificationEventType.RECEIVED, System.currentTimeMillis())?.let(events::add)

        val outcome = displayer.show(pushMessage)
        val shownAt = System.currentTimeMillis()
        when (outcome) {
            DisplayOutcome.Displayed -> notificationEvent(notificationId, NotificationEventType.DISPLAYED, shownAt)
            is DisplayOutcome.Suppressed ->
                notificationEvent(notificationId, NotificationEventType.SUPPRESSED, shownAt, outcome.reason)
            // A duplicate was reported when it first arrived; the other outcomes
            // aren't events the backend knows.
            DisplayOutcome.Duplicate, DisplayOutcome.Ignored, DisplayOutcome.Failed -> null
        }?.let(events::add)
        events.sendInBackground(sendExecutor)
        return outcome != DisplayOutcome.Ignored
    }
}

/**
 * Receives FCM messages and shows them as notifications, also while the app
 * isn't running. The plugin's manifest declares it, so apps need no setup.
 *
 * It doesn't override `onNewToken`: the Dart side picks up a new token when the
 * app starts or comes back to the foreground.
 */
class NotificationBackendMessagingService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        NotificationBackendMessaging.handleMessage(this, message)
    }
}
