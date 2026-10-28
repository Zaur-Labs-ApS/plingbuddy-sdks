import PlingBuddyExtension
import UserNotifications

/// The example's Notification Service Extension. It forwards pushes to the
/// SDK's helper, which shows the service's pushes unchanged and reports them received.
final class NotificationService: UNNotificationServiceExtension {
  private let plingBuddy = PlingBuddyNotificationService()

  override func didReceive(
    _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    // Shows in Console.app that the extension ran and can read the app's state
    // through the App Group. Never log the installation id or secret: device
    // logs are kept and can be read by anyone with the device.
    if let notificationId = PlingBuddyNotificationService.notificationId(from: request.content.userInfo) {
      let accepted = StateLocation.current().flatMap { EventCredentials.from(StateStore.peek($0.stateFile)) } != nil
      NSLog("plingbuddy example: received %@, %@", notificationId, accepted ? "installation found" : "no installation found (is the App Group set up?)")
    }
    if !plingBuddy.didReceive(request, withContentHandler: contentHandler) {
      contentHandler(request.content)
    }
  }

  override func serviceExtensionTimeWillExpire() {
    plingBuddy.serviceExtensionTimeWillExpire()
  }
}
