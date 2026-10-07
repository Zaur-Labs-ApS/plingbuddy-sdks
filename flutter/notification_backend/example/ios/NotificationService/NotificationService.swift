import UserNotifications
import notification_backend_extension

/// The example's Notification Service Extension. It forwards pushes to the
/// SDK's helper, which shows the notification service's pushes unchanged.
class NotificationService: UNNotificationServiceExtension {
  private let notificationBackend = NotificationBackendExtension()

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    // Shows in Console.app that the extension ran and can read what the app
    // shared through the App Group.
    if let notificationId = NotificationBackendExtension.notificationId(from: request.content.userInfo) {
      let subscriptionId = SharedStateStore.forAppGroup()?.read()?.subscriptionId
      NSLog(
        "notification_backend example: received %@ for subscription %@",
        notificationId,
        subscriptionId ?? "none (is the App Group set up?)"
      )
    }

    if !notificationBackend.didReceive(request, withContentHandler: contentHandler) {
      contentHandler(request.content)
    }
  }

  override func serviceExtensionTimeWillExpire() {
    notificationBackend.serviceExtensionTimeWillExpire()
  }
}
