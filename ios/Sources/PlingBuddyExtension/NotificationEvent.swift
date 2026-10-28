import Foundation

/// A notification event's `event_type`, as the backend's `events/notifications/` takes it.
public enum NotificationEventType: String {
  case received
  case displayed
  case suppressed
  case opened
  case dismissed
}

/// Why a notification wasn't shown, as the backend's `reason` takes it.
public enum SuppressionReason: String {
  /// The app was in the foreground and chose not to show it.
  case foreground
}

/// Builds the events for the backend's `events/notifications/`.
public enum NotificationEvent {
  /// An event saying `type` happened to `notificationId` at `date`, with
  /// `reason` for a suppressed one.
  ///
  /// Returns nil when `notificationId` isn't a UUID. The backend refuses a
  /// whole batch for one malformed event, so such an event is never queued.
  public static func make(
    notificationId: String,
    type: NotificationEventType,
    date: Date,
    reason: SuppressionReason? = nil
  ) -> [String: Any]? {
    // Only accepts the canonical 8-4-4-4-12 form, like the backend.
    guard UUID(uuidString: notificationId) != nil else { return nil }
    var event: [String: Any] = [
      "notification_id": notificationId,
      "event_type": type.rawValue,
      "occurred_at": EventReporter.occurredAt(date),
    ]
    if let reason {
      event["reason"] = reason.rawValue
    }
    return event
  }
}
