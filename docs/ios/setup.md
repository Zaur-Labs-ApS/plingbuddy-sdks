---
description: "Set up the PlingBuddy iOS SDK: the Push Notifications capability, initialize and the APNs callbacks in your AppDelegate, configuration and permission."
---

# Setup

## Push Notifications capability

1. In Xcode, add the **Push Notifications** capability to the app target. That gives the app the `aps-environment` entitlement APNs needs.
2. Use a provisioning profile with push enabled. APNs tokens only work in the environment that issued them, so the SDK reads `aps-environment` from the embedded profile and tells the service which one the token belongs to:
    - development profiles (builds run from Xcode) and simulator builds report `sandbox`;
    - ad hoc and enterprise profiles report `production`, as do builds without an embedded profile (App Store, TestFlight).

## Start the SDK

Start the SDK and forward the APNs callbacks in your `AppDelegate`. There's no swizzling.

```swift title="Swift"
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

- `initialize` runs on the main actor. Call it at every launch, in `didFinishLaunchingWithOptions`, so a tap that launched the app is reported. A SwiftUI app gets an `AppDelegate` with `@UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate` in its `App`.
- When the app knows its user at launch, pass it as well, so the first request already names the user: `initialize(configuration, externalId: "user-42")`. See [Users and data](users-and-data.md).
- `initialize` can be called again. Each call replaces the whole configuration, so pass every setting again, `baseUrl` included: a configuration without it goes to production, which starts a new installation there and forgets the stored user and data (see [Concepts](../concepts.md#application-and-environments)).
- A configuration with a blank `applicationId` or an invalid `baseUrl` is reported as `invalid_argument` and the whole call is ignored; the SDK keeps the configuration it had.

### Configuration

| Parameter | Default | |
|---|---|---|
| `applicationId` | | Your application's id, from its settings page in the dashboard ([Getting started](../getting-started.md#4-find-the-application-id)). |
| `baseUrl` | `PlingBuddy.productionUrl` | `PlingBuddy.stagingUrl` for [staging](../concepts.md#application-and-environments). It must be `https`, except for a local development server (`localhost` or a private address). |
| `showNotificationsInForeground` | `nil`: hidden | Whether the service's notifications show while the app is open. See [Notifications](notifications.md#notifications-while-the-app-is-open). |
| `fetchLocaleAndTimezone` | `false` | Fill in the user's country, language and time zone from the device. See [Users and data](users-and-data.md#country-language-and-time-zone). |
| `identityTokenProvider` | `nil` | For applications with [identity verification](users-and-data.md#identity-verification). |

For staging:

```swift title="Swift"
PlingBuddy.initialize(Configuration(
  applicationId: "<your staging application id>",
  baseUrl: PlingBuddy.stagingUrl
))
```

## Ask for permission

Ask when the app wants to offer notifications:

```swift title="Swift"
let allowed = await PlingBuddy.askForPermission()
```

- It shows the system prompt while iOS still can, and once the user has denied it, an alert offering the app's notification settings. It answers whether notifications are allowed afterwards.
- It also upgrades provisional (quiet) delivery to full authorization.
- Once notifications are allowed, the SDK registers for remote notifications itself, so don't call `registerForRemoteNotifications()` yourself. It only needs the two callbacks forwarded, as above.
- Change the alert's texts with a `SettingsPrompt`:

```swift title="Swift"
let allowed = await PlingBuddy.askForPermission(settingsPrompt: SettingsPrompt(
  title: "Notifications are off",
  message: "Open Settings to turn them on.",
  openButton: "Open Settings",
  cancelButton: "Not now"
))
```

`await PlingBuddy.permissionStatus()` reads the permission without prompting: `.granted`, `.provisional`, `.denied` or `.notDetermined`. `await PlingBuddy.pushToken()` answers the APNs token, as lowercase hex, while notifications are allowed, and otherwise `nil`; it gives up after 15 seconds without one. Like `askForPermission` and `deleteRecipient`, both are `async` and run on the main actor.

## Check that it works

The SDK logs nothing when registering succeeds. It logs errors (see [Errors](errors.md)) and a few notices starting with `plingbuddy:`, such as its state not being readable yet; read those too when something doesn't work. To check that the device registered, allow notifications on it, then open your application's **Recipients** in the dashboard:

- For a signed-in user, search for their external id.
- For an anonymous user, look at the top of the list, which is sorted by when each recipient was last seen. If other devices use the application too, sign in with an external id and search for it instead.

Open the recipient's device: **Last seen** is when the app last checked in, and **Environment** has to match the Apple connection's, or no notification reaches it ([Getting started](../getting-started.md#3-add-the-connections)). Then add it as a test device and send a test notification.
