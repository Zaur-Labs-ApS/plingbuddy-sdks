import UserNotifications
import plingbuddy_extension

/// The example's Notification Service Extension. It forwards pushes to the
/// SDK's helper, which shows the notification service's pushes unchanged and
/// reports them received.
class NotificationService: UNNotificationServiceExtension {
  private let plingBuddy = PlingBuddyExtension()

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    // Shows in Console.app that the extension ran and can read what the app
    // shared through the App Group. Never log the subscription id: with the
    // application id, it's what the service accepts as the device's credential,
    // and device logs are kept and can be read by anyone with the device.
    if let notificationId = PlingBuddyExtension.notificationId(from: request.content.userInfo) {
      let hasSubscription = SharedStateStore.forAppGroup()?.read() != nil
      NSLog(
        "plingbuddy example: received %@, %@",
        notificationId,
        hasSubscription ? "subscription shared" : "no subscription shared (is the App Group set up?)"
      )
    }

    if !plingBuddy.didReceive(request, withContentHandler: contentHandler) {
      contentHandler(request.content)
    }
  }

  override func serviceExtensionTimeWillExpire() {
    plingBuddy.serviceExtensionTimeWillExpire()
  }
}
