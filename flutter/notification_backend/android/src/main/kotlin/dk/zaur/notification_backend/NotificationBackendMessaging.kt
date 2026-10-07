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
     * Shows [message] as a notification, with its picture if it has one.
     * Messages are read from their `data`, or from their `notification` block
     * when `data` has no title or body. A notification id received before isn't
     * shown again, and nothing is shown while notifications or the SDK's
     * channel are turned off.
     *
     * Blocks while the picture loads, for up to 10 seconds, so call it from a
     * background thread. `onMessageReceived` already runs on one.
     *
     * @param context Any context, e.g. the messaging service.
     * @param message The message FCM delivered.
     * @return true if the SDK took care of the message: it showed it, or
     *   deliberately didn't (a duplicate, or notifications turned off). false if
     *   it had no title or body, so the app may handle it itself.
     */
    @JvmStatic
    fun handleMessage(context: Context, message: RemoteMessage): Boolean {
        val displayer = NotificationDisplayer(context, SeenNotificationIds(context), HttpsImageLoader())
        return displayer.show(PushMessage.from(message)) != DisplayOutcome.Ignored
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
