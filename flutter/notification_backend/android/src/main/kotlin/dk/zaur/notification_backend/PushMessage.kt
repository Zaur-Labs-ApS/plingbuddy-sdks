package dk.zaur.notification_backend

import com.google.firebase.messaging.RemoteMessage

/**
 * A push message from the notification backend. Blank values count as missing.
 *
 * @property notificationId The backend's id for this notification, a UUID.
 * @property title The notification's title, if any.
 * @property body The notification's text, if any.
 * @property imageUrl A picture to show with the notification, if any.
 */
internal data class PushMessage(
    val notificationId: String,
    val title: String?,
    val body: String?,
    val imageUrl: String?,
) {
    /** Whether there is a title or a body to show. */
    val hasContent: Boolean get() = title != null || body != null

    companion object {
        /**
         * Reads [message]'s `data`, which is all the notification backend sends.
         *
         * @return The message, or null if it has no `notification_id`, so it
         *   isn't from the notification backend and is left to the app.
         */
        fun from(message: RemoteMessage): PushMessage? {
            val data = message.data
            val notificationId = data["notification_id"].nonBlank() ?: return null
            return PushMessage(
                notificationId = notificationId,
                title = data["title"].nonBlank(),
                body = data["body"].nonBlank(),
                imageUrl = data["image"].nonBlank(),
            )
        }
    }
}

private fun String?.nonBlank(): String? = this?.takeIf { it.isNotBlank() }
