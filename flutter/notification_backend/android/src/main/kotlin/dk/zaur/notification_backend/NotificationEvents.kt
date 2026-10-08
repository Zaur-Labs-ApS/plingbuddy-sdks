package dk.zaur.notification_backend

import org.json.JSONObject

/** A notification event's `event_type`, as the backend's `events/notifications/` takes it. */
internal enum class NotificationEventType(val wireName: String) {
    RECEIVED("received"),
    DISPLAYED("displayed"),
    SUPPRESSED("suppressed"),
    OPENED("opened"),
    DISMISSED("dismissed"),
}

// Only the canonical 8-4-4-4-12 form: `UUID.fromString` also accepts strings
// like "1-1-1-1-1", which the backend refuses.
private val NOTIFICATION_UUID = Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")

/** Whether [notificationId] is a UUID the backend accepts as a `notification_id`. */
internal fun isNotificationUuid(notificationId: String): Boolean = NOTIFICATION_UUID.matches(notificationId)

/**
 * Builds a notification event for the backend: [type] happened to
 * [notificationId] at [atMillis], with [reason] for a suppressed one.
 *
 * Returns null when [notificationId] isn't a UUID. The backend refuses a whole
 * batch for one malformed event, so such an event is never queued.
 */
internal fun notificationEvent(
    notificationId: String,
    type: NotificationEventType,
    atMillis: Long,
    reason: SuppressionReason? = null,
): JSONObject? {
    if (!isNotificationUuid(notificationId)) return null
    val event = JSONObject()
        .put("notification_id", notificationId)
        .put("event_type", type.wireName)
        .put("occurred_at", occurredAt(atMillis))
    if (reason != null) event.put("reason", reason.wireName)
    return event
}
