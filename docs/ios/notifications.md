---
description: "How the PlingBuddy iOS SDK handles notifications: showing them while the app is open, the notification delegate, and the Notification Service Extension."
---

# Notifications

The service sends alert pushes, which iOS shows by itself. The SDK decides whether they show while the app is open, reports what happens to them, and, with a Notification Service Extension, reports that they arrived.

Delivery is at least once: the service may send a notification again when it didn't hear back from Apple. The copy has the same id, so it replaces the first while that's still in Notification Center, and the service counts it once.

## Notifications while the app is open

The service's notifications are hidden while the app is open, iOS's default, unless the configuration says so:

```swift title="Swift"
PlingBuddy.initialize(Configuration(
  applicationId: "<your application id>",
  showNotificationsInForeground: true
))
```

A hidden notification is reported to the service as suppressed.

## Notification delegate

iOS tells an app about a notification arriving while it's open, and about taps, through a single delegate on `UNUserNotificationCenter`.

- At `initialize` the SDK makes itself the delegate, and passes everything that isn't the service's on to the delegate that was there before. Taps on the service's notifications are passed on too, so your own code still sees them.
- If you set your own delegate after `initialize`, let the SDK answer first:

```swift title="Swift"
func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
  if PlingBuddy.handleWillPresent(notification, withCompletionHandler: completionHandler) { return }
  completionHandler([.banner, .list, .sound])  // other senders' notifications
}

func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                            withCompletionHandler completionHandler: @escaping () -> Void) {
  if PlingBuddy.handleDidReceive(response, withCompletionHandler: completionHandler) { return }
  completionHandler()  // other senders' notifications
}
```

Both return `false`, without calling `completionHandler`, for notifications that aren't the service's.

!!! warning "Other push SDKs"
    Push SDKs that take over the delegate after `initialize` and pass every call on to the one they replaced send their own notifications to the SDK, which hides them. Set your own delegate first and answer as above.

## Notification Service Extension

Optional. Notifications show without it, but then the service never learns that they arrived.

A Notification Service Extension is a small separate program in your app that iOS runs for each push before showing it. The service's pushes ask for it (`"mutable-content": 1`) and carry a `notification_id`. The SDK's helper, `PlingBuddyNotificationService`, shows them unchanged and reports them received. It waits for that report for at most 3 seconds; anything not sent by then is sent when the app next opens.

1. **Add the target:** *File → New → Target… → Notification Service Extension*, with a deployment target of iOS 15 or later.
2. **Add an App Group:** add the *App Groups* capability to **both** the app and the extension, with the same group, for example `group.com.example.myapp`.
3. **Tell the SDK the group:** add the key `PlingBuddyAppGroup`, with the group id as its value, to **both** targets' `Info.plist`. The SDK keeps its state file and event queue in the group, named after the app's bundle id. An app that adds the group in an update keeps its installation: the SDK moves its state into the group.
4. **Link the helper:** with Swift Package Manager, add the `PlingBuddyExtension` product of the same package to the extension target. With CocoaPods, give the extension target its own block in the Podfile, outside the app's target:

    ```ruby title="Ruby (Podfile)"
    target 'NotificationService' do
      use_frameworks!
      pod 'PlingBuddyExtension', :git => 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git', :tag => '1.1.0'
    end
    ```

5. **Forward pushes to it:**

    ```swift title="Swift"
    import PlingBuddyExtension
    import UserNotifications

    class NotificationService: UNNotificationServiceExtension {
      private let plingBuddy = PlingBuddyNotificationService()

      override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        if !plingBuddy.didReceive(request, withContentHandler: contentHandler) {
          contentHandler(request.content)  // not from the notification service
        }
      }

      override func serviceExtensionTimeWillExpire() {
        plingBuddy.serviceExtensionTimeWillExpire()
      }
    }
    ```

    `didReceive` returns `false`, without calling `contentHandler`, for pushes without a `notification_id`, so an extension that also serves other senders keeps handling theirs. To tell the service's pushes apart elsewhere, `PlingBuddyNotificationService.notificationId(from: userInfo)` answers a push's `notification_id`, or `nil` for another sender's.

To check it, run the app on a device, put it in the background and send a test notification from the dashboard. It should show as before, and the device's page in the dashboard should list the notification with `received` reported.

The extension logs nothing when its report succeeds. In Console.app, select the device and filter on the extension's process, named after its target (`NotificationService` in the example above): lines starting with `plingbuddy:` mean something went wrong, such as the App Group below.

If the App Group isn't set up in both targets, the extension still shows the notification but reports nothing. The app and the extension each check it for themselves:

- A target whose group can't be opened (it isn't in the target's capabilities or provisioning profile) logs `plingbuddy: can't open the App Group …` once per process, in its own process. Filter Console.app on the app's process too, not only the extension's.
- A target whose `Info.plist` has no `PlingBuddyAppGroup` key logs nothing, so check the key in both yourself.
