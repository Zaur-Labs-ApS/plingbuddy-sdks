package dk.zaur.plingbuddy.sdk

import android.annotation.SuppressLint
import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

/** The id of the one notification channel the SDK posts to. */
internal const val NOTIFICATION_CHANNEL_ID = "plingbuddy_default"

/** The intent extra holding the tapped notification's [PushMessage.notificationId]. */
internal const val EXTRA_NOTIFICATION_ID = "dk.zaur.plingbuddy.notification_id"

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

    /** Android refused to post the notification. */
    data object Failed : DisplayOutcome
}

/** Why a notification wasn't shown, with [wireName] as the backend's `reason` takes it. */
internal enum class SuppressionReason(val wireName: String) {
    /** Notifications are off for the app, or `POST_NOTIFICATIONS` isn't granted. */
    PERMISSION_DENIED("permission_denied"),

    /** The user turned off the SDK's notification channel. */
    CHANNEL_DISABLED("channel_disabled"),

    /** The app was in the foreground and chose not to show notifications there. */
    FOREGROUND("foreground"),
}

/**
 * Creates the SDK's notification channel, or updates its name if the app
 * changed it. Android keeps the importance and other settings the user chose,
 * so calling it again is safe. Does nothing below Android 8.
 *
 * The name comes from the `plingbuddy_channel_name` string, which
 * apps override by defining a string with the same name.
 */
internal fun ensureNotificationChannel(context: Context) {
    val channel = NotificationChannelCompat.Builder(
        NOTIFICATION_CHANNEL_ID,
        NotificationManagerCompat.IMPORTANCE_HIGH,
    )
        .setName(context.getString(R.string.plingbuddy_channel_name))
        .build()
    NotificationManagerCompat.from(context).createNotificationChannel(channel)
}

/**
 * Builds and posts notifications for push messages, without the app: it runs
 * in the messaging service, also when the app was killed.
 *
 * @param context Any context; the application context is used.
 * @param seenIds The ids of notifications already received, to skip duplicates.
 * @param imageLoader Loads a message's picture.
 * @param showInForeground Whether to show notifications while the app is in
 *   the foreground.
 * @param isInForeground Whether the app is in the foreground right now; only
 *   asked when [showInForeground] is false.
 */
internal class NotificationDisplayer(
    context: Context,
    private val seenIds: SeenNotificationIds,
    private val imageLoader: ImageLoader,
    private val showInForeground: Boolean = true,
    private val isInForeground: () -> Boolean = { false },
) {
    private val context = context.applicationContext
    private val notificationManager = NotificationManagerCompat.from(this.context)

    /**
     * Posts a notification for [message], unless it has nothing to show, was
     * received before, the user turned notifications off, or the app is in the
     * foreground and doesn't show them there.
     *
     * The notification id is the notification's tag, so it's the notification's
     * identity: an id that was shown or suppressed before isn't shown again.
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
        val notificationId = message.notificationId
        if (seenIds.contains(notificationId)) return DisplayOutcome.Duplicate

        // Checked before the channel is created: for an app targeting 12L or
        // lower, creating its first channel makes Android prompt for permission.
        if (!notificationManager.areNotificationsEnabled()) {
            return suppressed(notificationId, SuppressionReason.PERMISSION_DENIED)
        }
        ensureNotificationChannel(context)
        val channel = notificationManager.getNotificationChannelCompat(NOTIFICATION_CHANNEL_ID)
        if (channel?.importance == NotificationManagerCompat.IMPORTANCE_NONE) {
            return suppressed(notificationId, SuppressionReason.CHANNEL_DISABLED)
        }
        // After the permission checks, so `foreground` means it would have been shown.
        if (!showInForeground && isInForeground()) {
            return suppressed(notificationId, SuppressionReason.FOREGROUND)
        }

        val image = message.imageUrl?.let(imageLoader::load)
        try {
            notificationManager.notify(notificationId, NOTIFICATION_NUMBER, buildNotification(message, image))
        } catch (error: RuntimeException) {
            // E.g. the system server restarting. Not recorded, so a copy can still be shown.
            Log.e(TAG, "Could not post the notification", error)
            return DisplayOutcome.Failed
        }
        // Recorded only once posted: if the process is killed while the picture
        // loads, a copy of the same notification can still be shown.
        seenIds.add(notificationId)
        return DisplayOutcome.Displayed
    }

    /**
     * Records [notificationId] as seen, so a copy arriving after the user turns
     * notifications back on is still the same notification, not shown late.
     */
    private fun suppressed(notificationId: String, reason: SuppressionReason): DisplayOutcome {
        seenIds.add(notificationId)
        return DisplayOutcome.Suppressed(reason)
    }

    private fun buildNotification(message: PushMessage, image: Bitmap?): Notification {
        val builder = NotificationCompat.Builder(context, NOTIFICATION_CHANNEL_ID)
            .setSmallIcon(R.drawable.plingbuddy_ic_notification)
            .setContentTitle(message.title)
            .setContentText(message.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message.body))
            // The channel sets this from Android 8; below that, the notification does.
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            // If a copy is ever posted again, replacing the first doesn't sound again.
            .setOnlyAlertOnce(true)

        val color = ContextCompat.getColor(context, R.color.plingbuddy_color)
        if (Color.alpha(color) != 0) builder.setColor(color)

        if (image != null) {
            // Collapsed: a thumbnail, scaled down on its own so the notification
            // doesn't carry the full picture twice. Expanded: the full picture,
            // with the body as its caption, and no thumbnail repeating it.
            val thumbnailSize = context.resources.getDimensionPixelSize(android.R.dimen.notification_large_icon_width)
            builder.setLargeIcon(image.scaledToFit(thumbnailSize)).setStyle(
                NotificationCompat.BigPictureStyle()
                    .bigPicture(image)
                    .bigLargeIcon(null as Bitmap?)
                    .setSummaryText(message.body),
            )
        }

        openAppIntent(message.notificationId)?.let(builder::setContentIntent)
        builder.setDeleteIntent(dismissIntent(message.notificationId))
        return builder.build()
    }

    /**
     * Tells [NotificationDismissedReceiver] that the user dismissed the
     * notification, with its id as [EXTRA_NOTIFICATION_ID]. Made distinct per
     * notification the same way as [openAppIntent].
     */
    private fun dismissIntent(notificationId: String): PendingIntent {
        val intent = Intent(context, NotificationDismissedReceiver::class.java)
            .putExtra(EXTRA_NOTIFICATION_ID, notificationId)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) intent.setIdentifier(notificationId)
        return PendingIntent.getBroadcast(
            context,
            notificationId.hashCode(),
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    /**
     * Opens the app's launch activity, with the notification id as
     * [EXTRA_NOTIFICATION_ID] and the [TapKey] that tells [Taps] the tap is
     * the SDK's. Null if the app has no launch activity.
     */
    private fun openAppIntent(notificationId: String): PendingIntent? {
        val intent = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return null
        // Like FCM's own notifications: a running app gets the intent in
        // onNewIntent instead of a second copy of its activity.
        intent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        intent.putExtra(EXTRA_NOTIFICATION_ID, notificationId)
        TapKey.get(context)?.let { intent.putExtra(EXTRA_TAP_KEY, it) }

        // Android reuses a PendingIntent whose request code and intent match,
        // ignoring extras, so tapping an older notification would carry the
        // newest one's id. The identifier makes each intent distinct; below
        // Android 10 only the request code does, so two ids with the same hash
        // would still share one. Not a data URI: Flutter reads that as a deep link.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) intent.setIdentifier(notificationId)
        return PendingIntent.getActivity(
            context,
            notificationId.hashCode(),
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    private companion object {
        const val TAG = "plingbuddy"

        /** Notifications are told apart by tag, so they all share this number. */
        const val NOTIFICATION_NUMBER = 0
    }
}
