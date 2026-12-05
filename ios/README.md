# PlingBuddy iOS SDK

Registers an iOS app's devices with PlingBuddy, the notification service hosted by Zaur Labs, keeps them in sync, and reports what happens to the service's notifications. App owners don't run the service: they get an application id from Zaur Labs.

The SDK is written in Swift and has no framework dependency. Framework SDKs (the Flutter plugin in `../flutter`) are built on top of it. It has two modules:
- `PlingBuddySDK` for the app;
- `PlingBuddyExtension`, small enough for the app's Notification Service Extension.

## Install

The SDK isn't published yet. Inside this repository, add both pods with a path, as the example in `example/` does:

```ruby
target 'MyApp' do
  use_frameworks!
  pod 'PlingBuddySDK', :path => 'path/to/plingbuddy-sdks/ios'
  pod 'PlingBuddyExtension', :path => 'path/to/plingbuddy-sdks/ios'
end
```

The repository root is also a Swift package with the products `PlingBuddySDK` and `PlingBuddyExtension`. It needs iOS 15 or later.

## Setup

1. In Xcode, add the **Push Notifications** capability to the app target. That gives the app the `aps-environment` entitlement APNs needs.
2. Use a provisioning profile with push enabled. APNs tokens only work in the environment that issued them, so the SDK reads `aps-environment` from the embedded profile:
   - development profiles and simulator builds are reported as `sandbox`;
   - ad hoc profiles, and App Store and TestFlight builds, as `production`.
3. Start the SDK and forward the APNs callbacks in your `AppDelegate`. There's no swizzling.

```swift
import PlingBuddySDK

func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
  PlingBuddy.initialize(Configuration(applicationId: "<your application id>"))
  return true
}

func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
  PlingBuddy.didRegisterForRemoteNotifications(deviceToken: deviceToken)
}

func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
  PlingBuddy.didFailToRegisterForRemoteNotifications(error: error)
}
```

- Leave out `baseUrl` for the production service. For staging, pass `baseUrl: PlingBuddy.stagingUrl`.
- `initialize` can be called again; each call replaces the whole configuration, so pass every setting again, `baseUrl` included. A configuration without it goes to production, which starts a new installation there.
- Every call returns as soon as its change is saved on the device, except `deleteRecipient`, which answers how its first attempt ended, and calls made while a deletion is pending, which wait in memory until it ends (`deleteRecipient()` below). The SDK sends it itself, combines changes made together into one request, and sends again later when the service can't be reached.

Then ask for permission when the app wants to offer notifications:

```swift
let allowed = await PlingBuddy.askForPermission()
```

`askForPermission` shows the system prompt while iOS still can, and once the user has denied it, an alert offering the app's notification settings. Its texts can be changed with a `SettingsPrompt`. It also upgrades provisional (quiet) delivery to full authorization. `PlingBuddy.permissionStatus()` reads the permission without prompting, and `PlingBuddy.pushToken()` answers the APNs token, as hex, while notifications are allowed.

### Users, data and errors

They work the same as on Android, with the same names:
- `login(_:identityToken:)`, `logout()`;
- `setRecipientData(_:)`, `setTags(_:)`, `removeTags(_:)`, `setDeviceProperties(_:)`;
- `setNotificationPreference(.all)` or `(.required)`: the user's choice between all notifications and only the required ones. A promotional campaign leaves out the users who chose required only. Signing in from anonymous doesn't send the device's choice, so a user who already exists keeps theirs; call it again after `login` to apply it. A preference passed to `initialize` in `RecipientData` is your choice for whoever is signed in at that launch, so it's sent again for the signed-in user at the next `initialize` after a login;
- `deleteRecipient() async -> DeletionOutcome`, for the app's "delete my account" (App Store guideline 5.1.1(v)): it erases the current user's recipient on the service, with all their devices, notifications and events, then forgets the user on the device. It answers `.deleted`, `.pending` (the SDK keeps trying, also after a relaunch, but a later attempt can still be refused and reported to the error listener, so show the deletion as pending, not done) or `.refused` (the user and their data stay as they were; the reported error says why). Before the device's first unlock after a restart, the call answers `.pending` and waits in memory until the unlock, so a restart before it loses the request. A signed-in user can only be deleted when the application verifies identities; otherwise it's `.refused` with `identity_verification_required`, and your backend has to erase the user another way. Calls made meanwhile wait in memory and are applied after it; they aren't saved, so a relaunch before then loses them, and you pass your user and data to `initialize` at every launch anyway. The user's other devices aren't told: sign them out yourself;
- an `identityTokenProvider` in `Configuration` for applications with identity verification, which throws when it can't get a token right now and answers nil only when there's no token for the user;
- `setErrorListener(_:)`, which receives every error, `transient` for those that pass by themselves. Errors never contain the device's credentials or push token.

When the app knows its user at launch, pass it to `initialize(_:externalId:)`, so the first request already names the user.

## Notification delegate

iOS tells an app about a notification arriving while it's open, and about taps, through a single delegate on `UNUserNotificationCenter`.
- At `initialize` the SDK makes itself the delegate, and passes everything that isn't the service's on to the delegate that was there before. Taps on the service's notifications are passed on too, so your own code still sees them.
- The service's notifications are hidden while the app is open, unless the configuration says `showNotificationsInForeground: true`.
- If you set your own delegate after `initialize`, let the SDK answer first:

```swift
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

Both return `false`, without calling `completionHandler`, for notifications that aren't the service's. Push SDKs that take over the delegate after `initialize` and pass every call on to the one they replaced send their own notifications to the SDK, which hides them. Set your own delegate first and answer as above.

## Notification Service Extension

Optional. Notifications show without it, but then the service never learns that they arrived. The service's pushes carry `"mutable-content": 1` and a `notification_id`. The helper shows them unchanged and reports them received. It waits for that report for at most 3 seconds; anything not sent by then is sent when the app next opens.

1. **Add the target:** *File → New → Target… → Notification Service Extension*, with a deployment target of iOS 15 or later.
2. **Add an App Group:** add the *App Groups* capability to **both** the app and the extension, with the same group. Add the key `PlingBuddyAppGroup`, with the group id as its value, to **both** targets' `Info.plist`. The SDK keeps its state file and event queue in the group, named after the app's bundle id.
3. **Link the helper:** give the extension target `pod 'PlingBuddyExtension'` in the Podfile, outside the app's target, or the `PlingBuddyExtension` package product.
4. **Forward pushes to it:**

```swift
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

If the App Group can't be opened, the extension still shows the notification but reports nothing, and logs `plingbuddy: can't open the App Group …` once per process. An app that adds the App Group in an update keeps its installation: the SDK moves its state into the group.

## Events

| Event | When |
|---|---|
| `received` | In the Notification Service Extension, if the app has one |
| `displayed` | Shown while the app is open, found in Notification Center when the app comes to the foreground, or tapped |
| `suppressed` | Hidden while the app is open |
| `opened` | Tapped |
| `app_launched` | The app comes to the foreground for the first time since it was started, also after a launch in the background |
| `app_resumed` | The app comes back to the foreground after being in the background |
| `permission_granted`, `permission_provisional`, `permission_denied` | The permission changed since the app last looked |
| `token_refreshed` | The push token changed |

`dismissed` isn't reported on iOS: iOS only reports a swipe for categories that ask for it. A notification shown while the app wasn't running and swiped away before it next opens is never reported `displayed`.

## Privacy

The SDK sends data to PlingBuddy, the notification service hosted by Zaur Labs, which processes it on the app owner's behalf, as a service provider, to deliver the app's notifications.

**Collected automatically** once `initialize` is called:
- the installation id, a random id the SDK makes for this install;
- the APNs token;
- the app version, the OS name and version, whether notifications are allowed and the APNs environment;
- the [events](#events);
- with `fetchLocaleAndTimezone`, the country, language and time zone.

All of it is linked to the recipient and never used for tracking.

The SDK ships privacy manifests that declare it:
- **Device ID:** the installation id and the push token.
- **Product Interaction:** what the user did (opened a notification or the app, changed the permission), also for *Analytics*.
- **Other Usage Data:** delivery receipts and token refreshes, also for *Analytics*.
- **Other Data Types:** the rest.

Users can have this data deleted with `deleteRecipient()`, which erases it on the service.

The SDK uses no required-reason API. Add the data your app passes in (external id, recipient data, tags, device properties) to your own privacy details.

**Kept on the device:**
- **The state file:** one file in a directory of its own, in the App Group, or else in Application Support. It holds the installation id and its secret, the configuration, the user and the data waiting to be sent.
  - The directory is excluded from backup.
  - The file is readable after the first unlock.
  - It's never in `UserDefaults` or the keychain. A device-to-device transfer can still copy it, so the SDK notices a file made on another phone and starts a new installation, never using that phone's.
- **Events** wait in the same container until they're sent, for at most 30 days.

The secret is a credential that only leaves the device in requests to the service, and isn't declared as collected data. `identifierForVendor`, which the SDK keeps to notice a state file copied from another phone, is never sent, nor declared.

## License

MIT, see [LICENSE](../LICENSE).
