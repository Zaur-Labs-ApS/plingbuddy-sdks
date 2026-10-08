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
/// It shows the notification unchanged, and reports to the service that it was
/// received. That needs the App Group the app shares its subscription through;
/// without one the notification is shown and nothing is reported.
public final class NotificationBackendExtension {
  /// The payload key, next to `aps`, holding the id the service gave this
  /// notification.
  static let notificationIdKey = "notification_id"

  private let makeReporter: () -> EventReporter
  private let deliveryCap: TimeInterval

  private let lock = NSLock()
  /// Hands the content to iOS. Taken under `lock` by whoever delivers first:
  /// the finished report, the cap or `serviceExtensionTimeWillExpire`, which
  /// can run on different threads at the same time. So it runs once.
  private var pendingDelivery: (() -> Void)?

  /// Creates the helper, reporting through the App Group named in the
  /// extension's Info.plist.
  public convenience init() {
    self.init(makeReporter: { EventReporter(appGroupIn: .main) })
  }

  /// Creates the helper with `makeReporter` and a `deliveryCap` in seconds:
  /// how long the notification may wait for the `received` event to be sent.
  /// Tests pass a reporter on a stubbed network and a shorter cap.
  init(makeReporter: @escaping () -> EventReporter, deliveryCap: TimeInterval = 3) {
    self.makeReporter = makeReporter
    self.deliveryCap = deliveryCap
  }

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

  /// Handles a push from the notification service: reports that it was
  /// received and passes its content to `contentHandler`. Returns false,
  /// without calling `contentHandler`, for a push from another sender, which
  /// the caller must then deliver itself.
  ///
  /// The `received` event is queued, then sent, and the content is delivered
  /// once the send is done or after 3 seconds, whichever comes first, so a
  /// slow network delays the notification by at most that. iOS may end the
  /// extension soon after delivery; an event that wasn't sent by then stays
  /// queued, and the app sends it later.
  public func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) -> Bool {
    guard let notificationId = Self.notificationId(from: request.content.userInfo) else { return false }

    let content = request.content
    lock.lock()
    let earlierDelivery = pendingDelivery
    pendingDelivery = { contentHandler(content) }
    lock.unlock()
    // iOS hands an extension one push at a time; if it ever reused this
    // helper while one was pending, that one still gets its content.
    earlierDelivery?()

    guard let event = NotificationEvent.make(notificationId: notificationId, type: .received, date: Date()) else {
      deliverPending()
      return true
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + deliveryCap) {
      self.deliverPending()
    }
    makeReporter().report(event, to: .notifications) {
      self.deliverPending()
    }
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
