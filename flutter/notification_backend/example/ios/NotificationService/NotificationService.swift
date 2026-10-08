import UserNotifications
import notification_backend_extension

/// The example's Notification Service Extension. It forwards pushes to the
/// SDK's helper, which shows the notification service's pushes unchanged and
/// reports them received.
class NotificationService: UNNotificationServiceExtension {
  private let notificationBackend = NotificationBackendExtension()

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    // Shows in Console.app that the extension ran and can read what the app
    // shared through the App Group. Never log the subscription id: with the
    // application id, it's what the service accepts as the device's credential,
    // and device logs are kept and can be read by anyone with the device.
    if let notificationId = NotificationBackendExtension.notificationId(from: request.content.userInfo) {
      let hasSubscription = SharedStateStore.forAppGroup()?.read() != nil
      NSLog(
        "notification_backend example: received %@, %@",
        notificationId,
        hasSubscription ? "subscription shared" : "no subscription shared (is the App Group set up?)"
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
