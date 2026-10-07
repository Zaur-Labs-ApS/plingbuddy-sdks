import Foundation
import UserNotifications

/// Handles the notification service's pushes in an app's Notification Service
/// Extension. It doesn't depend on Flutter, which extensions can't link.
///
/// Keep one instance in your `UNNotificationServiceExtension` subclass and
/// forward both of its methods:
///
/// ```swift
/// class NotificationService: UNNotificationServiceExtension {
///   private let notificationBackend = NotificationBackendExtension()
///
///   override func didReceive(
///     _ request: UNNotificationRequest,
///     withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
///   ) {
///     if !notificationBackend.didReceive(request, withContentHandler: contentHandler) {
///       contentHandler(request.content)
///     }
///   }
///
///   override func serviceExtensionTimeWillExpire() {
///     notificationBackend.serviceExtensionTimeWillExpire()
///   }
/// }
/// ```
///
/// For now it shows the notification unchanged.
public final class NotificationBackendExtension {
  /// The payload key, next to `aps`, holding the id the service gave this
  /// notification.
  static let notificationIdKey = "notification_id"

  private let lock = NSLock()
  /// Hands the content to iOS. Taken under `lock` by whoever delivers first,
  /// so it runs once even if iOS calls `serviceExtensionTimeWillExpire` on
  /// another thread at the same time.
  private var pendingDelivery: (() -> Void)?

  /// Creates the helper.
  public init() {}

  /// Returns the `notification_id` in a push's `userInfo`, or nil if it has
  /// none, which means another sender sent it. A blank id counts as none.
  public static func notificationId(from userInfo: [AnyHashable: Any]) -> String? {
    guard let notificationId = userInfo[notificationIdKey] as? String,
      !notificationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return nil
    }
    return notificationId
  }

  /// Handles a push from the notification service and passes its content to
  /// `contentHandler`. Returns false, without calling `contentHandler`, for a
  /// push from another sender, which the caller must then deliver itself.
  public func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) -> Bool {
    guard Self.notificationId(from: request.content.userInfo) != nil else { return false }

    let content = request.content
    lock.lock()
    pendingDelivery = { contentHandler(content) }
    lock.unlock()
    deliverPending()
    return true
  }

  /// Delivers a notification still being handled, unchanged, before iOS gives
  /// up on the extension. Call it from your extension's
  /// `serviceExtensionTimeWillExpire`.
  public func serviceExtensionTimeWillExpire() {
    deliverPending()
  }

  private func deliverPending() {
    lock.lock()
    let delivery = pendingDelivery
    pendingDelivery = nil
    lock.unlock()
    delivery?()
  }
}
