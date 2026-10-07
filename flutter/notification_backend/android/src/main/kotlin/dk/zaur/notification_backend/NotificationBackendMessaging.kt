package dk.zaur.notification_backend

import android.content.Context
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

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
     * channel are turned off.
     *
     * Blocks while the picture loads, for up to 5 seconds, so call it from a
     * background thread. `onMessageReceived` already runs on one.
     *
     * @param context Any context, e.g. the messaging service.
     * @param message The message FCM delivered.
     * @return true if the message was the notification backend's: the SDK showed
     *   it, or deliberately didn't (a duplicate, or notifications turned off).
     *   false if it's another sender's, or has no title or body, so the app may
     *   handle it itself.
     */
    @JvmStatic
    fun handleMessage(context: Context, message: RemoteMessage): Boolean {
        val pushMessage = PushMessage.from(message) ?: return false
        val displayer = NotificationDisplayer(context, SeenNotificationIds(context), HttpsImageLoader())
        return displayer.show(pushMessage) != DisplayOutcome.Ignored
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
