package dk.zaur.notification_backend

import com.google.firebase.messaging.RemoteMessage

/**
 * The parts of an FCM message the SDK shows. Blank values count as missing.
 *
 * @property notificationId The backend's id for this notification, a UUID. Null
 *   for messages from other senders.
 * @property title The notification's title, if any.
 * @property body The notification's text, if any.
 * @property imageUrl A picture to show with the notification, if any.
 */
internal data class PushMessage(
    val notificationId: String?,
    val title: String?,
    val body: String?,
    val imageUrl: String?,
) {
    /** Whether there is a title or a body to show. */
    val hasContent: Boolean get() = title != null || body != null

    companion object {
        /**
         * Reads [message]'s `data`, which is all the notification backend
         * sends. When `data` has neither a title nor a body, the message's
         * `notification` block is used instead, as sent by e.g. the Firebase
         * console; Android only hands those to the app while it's in the
         * foreground, and shows them itself otherwise.
         */
        fun from(message: RemoteMessage): PushMessage {
            val data = message.data
            val fromData = PushMessage(
                notificationId = data["notification_id"].nonBlank(),
                title = data["title"].nonBlank(),
                body = data["body"].nonBlank(),
                imageUrl = data["image"].nonBlank(),
            )
            val notification = message.notification
            if (fromData.hasContent || notification == null) return fromData

            return fromData.copy(
                title = notification.title.nonBlank(),
                body = notification.body.nonBlank(),
                imageUrl = notification.imageUrl?.toString().nonBlank(),
            )
        }
    }
}

private fun String?.nonBlank(): String? = this?.takeIf { it.isNotBlank() }
