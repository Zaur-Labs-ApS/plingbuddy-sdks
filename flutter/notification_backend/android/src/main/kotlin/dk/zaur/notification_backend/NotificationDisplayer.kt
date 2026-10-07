package dk.zaur.notification_backend

import android.annotation.SuppressLint
import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import java.util.UUID

/** The id of the one notification channel the SDK posts to. */
internal const val NOTIFICATION_CHANNEL_ID = "notification_backend_default"

/** The intent extra holding the tapped notification's [PushMessage.notificationId]. */
internal const val EXTRA_NOTIFICATION_ID = "dk.zaur.notification_backend.notification_id"

/** What [NotificationDisplayer.show] did with a message. */
internal sealed interface DisplayOutcome {
    /** The notification was posted. */
    data object Displayed : DisplayOutcome

    /** A notification with the same id was received before, so nothing was posted. */
    data object Duplicate : DisplayOutcome

    /** The message had neither a title nor a body, so there was nothing to show. */
    data object Ignored : DisplayOutcome

    /** The message was meant to be shown, but the user turned notifications off. */
    data class Suppressed(val reason: SuppressionReason) : DisplayOutcome
}

/** Why a notification wasn't shown. */
internal enum class SuppressionReason {
    /** Notifications are off for the app, or `POST_NOTIFICATIONS` isn't granted. */
    PERMISSION_DENIED,

    /** The user turned off the SDK's notification channel. */
    CHANNEL_DISABLED,
}

/**
 * Creates the SDK's notification channel, or updates its name if the app
 * changed it. Android keeps the importance and other settings the user chose,
 * so calling it again is safe. Does nothing below Android 8.
 *
 * The name comes from the `notification_backend_channel_name` string, which
 * apps override by defining a string with the same name.
 */
internal fun ensureNotificationChannel(context: Context) {
    val channel = NotificationChannelCompat.Builder(
        NOTIFICATION_CHANNEL_ID,
        NotificationManagerCompat.IMPORTANCE_HIGH,
    )
        .setName(context.getString(R.string.notification_backend_channel_name))
        .build()
    NotificationManagerCompat.from(context).createNotificationChannel(channel)
}

/**
 * Builds and posts notifications for push messages, without Flutter: it runs
 * in the messaging service, also when the app was killed.
 *
 * @param context Any context; the application context is used.
 * @param seenIds The ids of notifications already received, to skip duplicates.
 * @param imageLoader Loads a message's picture.
 */
internal class NotificationDisplayer(
    context: Context,
    private val seenIds: SeenNotificationIds,
    private val imageLoader: ImageLoader,
) {
    private val context = context.applicationContext
    private val notificationManager = NotificationManagerCompat.from(this.context)

    /**
     * Posts a notification for [message], unless it has nothing to show, was
     * received before or the user turned notifications off.
     *
     * The backend's notification id is the notification's tag, so it's the
     * notification's identity. A message without one, from another sender, gets
     * a random tag and is never treated as a duplicate.
     *
     * Blocks while the message's picture loads, so don't call it on the main
     * thread. Without a picture, or if it can't be loaded, the notification is
     * shown with text only.
     *
     * @return What was done with the message.
     */
    // areNotificationsEnabled() is false without POST_NOTIFICATIONS, so notify() is guarded.
    @SuppressLint("MissingPermission")
    fun show(message: PushMessage): DisplayOutcome {
        if (!message.hasContent) return DisplayOutcome.Ignored

        // Recorded before the checks below: a copy arriving after the user turns
        // notifications back on is still the same notification.
        val notificationId = message.notificationId
        if (notificationId != null && !seenIds.add(notificationId)) return DisplayOutcome.Duplicate

        ensureNotificationChannel(context)
        if (!notificationManager.areNotificationsEnabled()) {
            return DisplayOutcome.Suppressed(SuppressionReason.PERMISSION_DENIED)
        }
        val channel = notificationManager.getNotificationChannelCompat(NOTIFICATION_CHANNEL_ID)
        if (channel?.importance == NotificationManagerCompat.IMPORTANCE_NONE) {
            return DisplayOutcome.Suppressed(SuppressionReason.CHANNEL_DISABLED)
        }

        val tag = notificationId ?: UUID.randomUUID().toString()
        val image = message.imageUrl?.let(imageLoader::load)
        notificationManager.notify(tag, NOTIFICATION_NUMBER, buildNotification(message, tag, image))
        return DisplayOutcome.Displayed
    }

    private fun buildNotification(message: PushMessage, tag: String, image: Bitmap?): Notification {
        val builder = NotificationCompat.Builder(context, NOTIFICATION_CHANNEL_ID)
            .setSmallIcon(R.drawable.notification_backend_ic_notification)
            .setContentTitle(message.title)
            .setContentText(message.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message.body))
            // The channel sets this from Android 8; below that, the notification does.
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            // If a copy ever gets past seenIds, replacing the first doesn't sound again.
            .setOnlyAlertOnce(true)

        val color = ContextCompat.getColor(context, R.color.notification_backend_color)
        if (Color.alpha(color) != 0) builder.setColor(color)

        if (image != null) {
            // Collapsed: a thumbnail. Expanded: the full picture, with the body
            // as its caption, and no thumbnail repeating it.
            builder.setLargeIcon(image).setStyle(
                NotificationCompat.BigPictureStyle()
                    .bigPicture(image)
                    .bigLargeIcon(null as Bitmap?)
                    .setSummaryText(message.body),
            )
        }

        openAppIntent(message.notificationId, tag)?.let(builder::setContentIntent)
        return builder.build()
    }

    /**
     * Opens the app's launch activity, with the notification id as
     * [EXTRA_NOTIFICATION_ID]. Null if the app has no launch activity.
     */
    private fun openAppIntent(notificationId: String?, tag: String): PendingIntent? {
        val intent = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return null
        // Like FCM's own notifications: a running app gets the intent in
        // onNewIntent instead of a second copy of its activity.
        intent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (notificationId != null) intent.putExtra(EXTRA_NOTIFICATION_ID, notificationId)

        // Android reuses a PendingIntent with the same request code and intent,
        // so each notification needs its own code, or tapping an older one would
        // carry the newest one's id.
        return PendingIntent.getActivity(
            context,
            tag.hashCode(),
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    private companion object {
        /** Notifications are told apart by tag, so they all share this number. */
        const val NOTIFICATION_NUMBER = 0
    }
}
