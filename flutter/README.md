# PlingBuddy Flutter SDK

The Flutter plugin `plingbuddy` registers a device with PlingBuddy, the notification service hosted by Zaur Labs, keeps it in sync, and reports what happens to the service's notifications. App owners don't run the service: they get an application id from Zaur Labs.

The work is done by the PlingBuddy SDKs for Android (`../android`) and iOS (`../ios`); the plugin forwards each call to them.

- On iOS it uses APNs directly, with no Firebase.
- On Android it uses Firebase Cloud Messaging (FCM).

The SDK:
- asks the user for notification permission. If the user turned notifications off for good, it offers to open the app's settings instead.
- registers this install of the app with the service, and keeps its push token, permission, app and OS versions and data in sync. Every call returns once its change is saved on the device, except `deleteRecipient`, which answers how its first attempt ended, and calls made while a deletion is pending, which wait in memory until it ends ([Deleting the user](#deleting-the-user)); the SDK sends it itself, combining changes made together, and sends again later when the service can't be reached.
- knows the app's signed-in user, and moves the device between users when they sign in and out.
- shows the service's notifications on Android, where they arrive as data messages that Android doesn't show by itself. See [Android notifications](#android-notifications).
- ships a helper for an optional iOS Notification Service Extension. See [iOS notification service extension](#ios-notification-service-extension).
- reports what happens to the service's notifications (received, shown, hidden, opened, dismissed) and to the device (app opened, permission changed, token refreshed). See [Events](#events).

Supported platforms: iOS 15+ and Android 7.0 (API 24)+. On other platforms every call reports an `unsupported_platform` error (see [Errors](#errors)) and does nothing else.

## Install

Neither the plugin nor the native SDKs are published yet, so the app builds them from a checkout of this repository. With the repository cloned at `path/to/plingbuddy-sdks`:

```yaml
# pubspec.yaml
dependencies:
  plingbuddy:
    path: path/to/plingbuddy-sdks/flutter
```

```kotlin
// android/settings.gradle.kts, after include(":app")
includeBuild("path/to/plingbuddy-sdks/android")
```

```ruby
# ios/Podfile, inside target 'Runner'
pod 'PlingBuddySDK', :path => 'path/to/plingbuddy-sdks/ios'
pod 'PlingBuddyExtension', :path => 'path/to/plingbuddy-sdks/ios'
```

Paths in `settings.gradle.kts` are relative to `android/`, and in the Podfile to `ios/`. The example in `example/` is set up this way. The iOS side is CocoaPods only for now; Swift Package Manager comes back once the SDKs are published.

## iOS setup

1. In Xcode, add the **Push Notifications** capability to the Runner target. That gives the app the `aps-environment` entitlement APNs needs.
2. Use a provisioning profile with push enabled. APNs tokens only work in the environment that issued them, so the SDK reads `aps-environment` from the embedded profile and tells the service which one the token belongs to:
   - Development profiles (builds run from Xcode) and simulator builds report `sandbox`.
   - Ad hoc and enterprise profiles report `production`, as do builds without an embedded profile (App Store, TestFlight).

The plugin passes the APNs callbacks of your `FlutterAppDelegate` on to the SDK; there's no swizzling.

### Notification delegate

iOS tells an app about a notification arriving while it's open, and about taps, through a single delegate on `UNUserNotificationCenter`. The SDK needs those calls, so when the plugin registers it makes the SDK the delegate, passing everything that isn't the service's on to the delegate that was there before. Taps on the service's notifications are passed on too, so your own code still sees them.

Which setup you need depends on what else in your app uses that delegate:

| Your app | What to do |
|---|---|
| Nothing else uses the delegate | Nothing |
| `flutter_local_notifications`, or anything else that makes your `AppDelegate` the delegate | Nothing |
| Your own delegate, set after the plugin registered | [Let the SDK answer first](#your-own-delegate) |
| `firebase_messaging`, or another push SDK that takes over the delegate | [Use the AppDelegate setup](#other-push-sdks) |

#### Your own delegate

Setting the delegate yourself replaces the SDK's. Let the SDK answer for the service's notifications first:

```swift
import PlingBuddySDK

func userNotificationCenter(
  _ center: UNUserNotificationCenter,
  willPresent notification: UNNotification,
  withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
) {
  if PlingBuddy.handleWillPresent(notification, withCompletionHandler: completionHandler) { return }
  completionHandler([.banner, .list, .sound])  // other senders' notifications
}

func userNotificationCenter(
  _ center: UNUserNotificationCenter,
  didReceive response: UNNotificationResponse,
  withCompletionHandler completionHandler: @escaping () -> Void
) {
  if PlingBuddy.handleDidReceive(response, withCompletionHandler: completionHandler) { return }
  completionHandler()  // other senders' notifications
}
```

Both return `false`, without calling `completionHandler`, for notifications that aren't the service's.

#### Other push SDKs

Some push SDKs, such as `firebase_messaging`, take over the delegate when the app finishes launching, after this plugin registered, and pass every call on to the delegate they replaced. Their own notifications then reach the SDK, which has nothing to pass them on to and hides them. Without changes, **their notifications don't show while your app is open**. The service's notifications, taps and events keep working.

The fix is to make your `AppDelegate` the delegate before the plugins register. Neither this plugin nor `firebase_messaging` replaces a `FlutterAppDelegate`; it passes each call on to every plugin. Let the SDK answer for the service's notifications, and hand the rest to `super`, which reaches `firebase_messaging`:

```swift
import Flutter
import PlingBuddySDK
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Before the plugins register, so none of them takes over the delegate.
    UNUserNotificationCenter.current().delegate = self
    GeneratedPluginRegistrant.register(with: self)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if PlingBuddy.handleWillPresent(notification, withCompletionHandler: completionHandler) { return }
    super.userNotificationCenter(center, willPresent: notification, withCompletionHandler: completionHandler)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if PlingBuddy.handleDidReceive(response, withCompletionHandler: completionHandler) { return }
    super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
  }
}
```

If your app registers its plugins elsewhere, for example in `didInitializeImplicitFlutterEngine` with scenes, keep that and only add the first line of `didFinishLaunchingWithOptions` and the two overrides. The service's notifications never reach `firebase_messaging` this way, so its `onMessage` and `onMessageOpenedApp` don't see them. Its own notifications are presented as you set with `setForegroundNotificationPresentationOptions`.

## iOS notification service extension

Optional. Notifications show without it, but then the service never learns that they arrived.

A Notification Service Extension is a small separate program in your app that iOS runs for each push before showing it. The service's pushes ask for it (`"mutable-content": 1`) and carry a `notification_id`. The SDK's helper, `PlingBuddyNotificationService`, shows them unchanged and tells the service the notification was received, which only an extension can do while the app isn't running. It waits for that for at most 3 seconds before handing the notification to iOS; what isn't sent by then is sent when the app next opens.

A Flutter plugin can't add an extension to your app, so you add it in Xcode. The helper doesn't depend on Flutter, which extensions can't link. The extension reads this install's credentials from an *App Group*, a storage area your app and its extension share, where the SDK keeps its state.

1. **Add the target.** Open `ios/Runner.xcworkspace`, choose *File → New → Target… → Notification Service Extension* and name it, for example, `NotificationService`. Set its deployment target to iOS 15 or later. If Xcode offers to activate the new scheme, choose *Cancel* to stay on Runner.
2. **Fix the build order.** In the Runner target's *Build Phases*, drag *Embed Foundation Extensions* above *Thin Binary*. Otherwise Xcode reports a cycle inside Runner.
3. **Match the app's version.** iOS requires an extension to have its app's version and build number.
   - In the extension's build settings, set *Marketing Version* (`MARKETING_VERSION`) to `$(FLUTTER_BUILD_NAME)` and *Current Project Version* (`CURRENT_PROJECT_VERSION`) to `$(FLUTTER_BUILD_NUMBER)`.
   - These come from `Flutter/Generated.xcconfig`, so give the extension an xcconfig per build configuration that includes it, and set each one as the configuration's base in the project's *Info* tab. Include the extension's Pods xcconfig too. For `Debug`:

     ```
     #include? "../Pods/Target Support Files/Pods-NotificationService/Pods-NotificationService.debug.xcconfig"
     #include "../Flutter/Generated.xcconfig"
     ```

     Do the same for `Release` and `Profile`.
4. **Add an App Group.** In *Signing & Capabilities*, add the *App Groups* capability to **both** the Runner and the extension target, with the same group, for example `group.com.example.myapp`.
5. **Tell the SDK the group.** Add the key `PlingBuddyAppGroup`, with the group id as its value, to **both** `Runner/Info.plist` and the extension's `Info.plist`. The SDK keeps its state and event queue in the group; an app that adds the group in an update keeps its installation, because the SDK moves its state there.
6. **Link the helper.** Add the extension target to `ios/Podfile`, outside the `Runner` target so it doesn't get Flutter, then run `flutter build ios --config-only` or `pod install`:

   ```ruby
   target 'NotificationService' do
     use_frameworks!

     pod 'PlingBuddyExtension', :path => 'path/to/plingbuddy-sdks/ios'
   end
   ```
7. **Forward pushes to the helper.** Replace the extension's `NotificationService.swift` with:

   ```swift
   import PlingBuddyExtension
   import UserNotifications

   class NotificationService: UNNotificationServiceExtension {
     private let plingBuddy = PlingBuddyNotificationService()

     override func didReceive(
       _ request: UNNotificationRequest,
       withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
     ) {
       if !plingBuddy.didReceive(request, withContentHandler: contentHandler) {
         // Not from the notification service; handle other senders' pushes here.
         contentHandler(request.content)
       }
     }

     override func serviceExtensionTimeWillExpire() {
       plingBuddy.serviceExtensionTimeWillExpire()
     }
   }
   ```

   `didReceive` returns false, without calling `contentHandler`, for pushes without a `notification_id`, so an extension that also serves other senders keeps handling theirs.

To check it, run the app on a device, put it in the background and send a test notification from the dashboard. It should show as before, and the dashboard should count it as received. In Console.app, select the device and filter on the process name of the extension to see it run.

If the App Group can't be opened (the key is missing, or the group isn't in a target's capabilities or provisioning profile), the extension still shows the notification but reports nothing, and logs `plingbuddy: can't open the App Group …` once per process.

## Android setup

1. Create a Firebase project, register your Android app in it and download `google-services.json` into `android/app/`.
2. Apply the Google services Gradle plugin.

   In `android/settings.gradle.kts`:

   ```kotlin
   plugins {
       // ...
       id("com.google.gms.google-services") version "4.4.4" apply false
   }
   ```

   In `android/app/build.gradle.kts`:

   ```kotlin
   plugins {
       // ...
       id("com.google.gms.google-services")
   }
   ```

Without Firebase set up, the SDK still runs, but never gets a token.

The SDK's manifest already declares `INTERNET` and `POST_NOTIFICATIONS`, so the app needs no permission entries of its own.

On Android 13+, the system permission prompt only appears for apps that target API 33 or higher. For apps that target lower, Android shows its own prompt when the app creates its first notification channel; `askForPermission()` then shows the Settings dialog instead.

## Android notifications

The notification service sends Android *data messages*, which Android doesn't show by itself. The SDK's messaging service shows them, also while the app is in the background or not running. It needs no setup, unless the app uses `firebase_messaging` (see below).

- **Duplicates:** every notification has an id. The service may send a notification again when it didn't hear back from FCM, and a copy of one the device already received isn't shown again, even if the user dismissed the first.
- **Turned off:** nothing is shown while notifications, or the SDK's channel, are turned off for the app.
- **In the foreground:** shown, unless the configuration says `showNotificationsInForeground: false`.
- **Pictures:** a notification with a picture shows it when expanded. The picture is downloaded over https only, at most 5 MB and within 5 seconds; otherwise the notification is shown without it.
- **Tapping** opens the app's launch activity, with the notification's id in the `dk.zaur.plingbuddy.notification_id` intent extra. A running app gets the intent in `onNewIntent`, and native activities on top of the launch activity are closed. The SDK reports the tap when an activity starts with it, and the plugin passes it on from the Flutter activity's `onNewIntent`.
- **Only the service's messages** are shown: those whose `data` has a `notification_id`. Messages from other senders, including ones with a `notification` block, are left to the app.

### Channel, icon and colour

The SDK posts to one notification channel, `plingbuddy_default`, named "Notifications" (translated to Danish, Swedish, Norwegian, Finnish and German) with high importance: a heads-up banner with sound. It's created once the user allows notifications through `askForPermission()`, or else with the first notification. After that, only the user can change its importance, in the system settings.

To change the name, the small icon or the accent colour, define a resource with the same name in your app's `android/app/src/main/res/`:

```xml
<!-- values/strings.xml, plus values-da/strings.xml etc. for translations -->
<string name="plingbuddy_channel_name">News</string>

<!-- values/colors.xml; the default, transparent, means no accent colour -->
<color name="plingbuddy_color">#FF1E88E5</color>
```

The small icon is `drawable/plingbuddy_ic_notification`, a white bell by default. Replace it with a vector drawable of the same name in `res/drawable/` (in Android Studio: *New → Vector Asset*). Android draws only the icon's shape, from its transparency, so it must be white on transparent; a full-colour launcher icon shows as a white square.

### Using firebase_messaging too

Android delivers FCM messages to only one messaging service per app. The `firebase_messaging` plugin declares one too, with the same priority as the SDK's, so either may get them: if it's `firebase_messaging`'s, the service's notifications are never shown.

`firebase_messaging` receives messages for its Dart handlers through a separate broadcast receiver, and uses its service only for `onTokenRefresh`. So declare one service in your app that does both: it extends `firebase_messaging`'s service and passes messages to the SDK. In `android/app/src/main/kotlin/<your package>/AppMessagingService.kt`:

```kotlin
package <your package>

import com.google.firebase.messaging.RemoteMessage
import dk.zaur.plingbuddy.sdk.PlingBuddyMessaging
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService

class AppMessagingService : FlutterFirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        PlingBuddyMessaging.handleMessage(this, message)
    }
}
```

Then declare it in `android/app/src/main/AndroidManifest.xml` and remove both plugins' services:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <application>
        <!-- ... -->
        <service android:name=".AppMessagingService" android:exported="false">
            <intent-filter>
                <action android:name="com.google.firebase.MESSAGING_EVENT" />
            </intent-filter>
        </service>
        <service
            android:name="dk.zaur.plingbuddy.sdk.PlingBuddyMessagingService"
            tools:node="remove" />
        <service
            android:name="io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService"
            tools:node="remove" />
    </application>
</manifest>
```

This was checked against `firebase_messaging` 15.2.10. The service's messages also reach your `onMessage` and `onBackgroundMessage` handlers. If those show notifications themselves, skip messages whose `data` has a `notification_id`, or users get them twice.

Any other SDK with its own messaging service works the same way: call `PlingBuddyMessaging.handleMessage(context, message)` from the one service you keep. It blocks while a picture loads, so call it from `onMessageReceived` or another background thread. It returns `false` for a message that isn't the service's, or has no title or body, which the SDK left alone.

## Usage

Zaur Labs provides your application's `applicationId`. The SDK talks to PlingBuddy's production service unless the configuration names another `baseUrl` (see [Staging](#staging)).

```dart
import 'package:plingbuddy/plingbuddy.dart';

final plingBuddy = PlingBuddy();

// At startup. The SDK remembers the user, so a launch without one keeps it;
// a device without a user belongs to an anonymous recipient.
await plingBuddy.initialize(const Configuration(applicationId: '<your application id>'));

// When the app wants to offer notifications. Returns whether they're allowed.
final allowed = await plingBuddy.askForPermission(
  // Optional texts for the dialog shown when notifications were turned off before.
  settingsPrompt: const SettingsPrompt(
    title: 'Notifications are off',
    message: 'Open Settings to turn them on.',
    openButton: 'Open Settings',
    cancelButton: 'Not now',
  ),
);
```

- `permissionStatus()` reads the permission without prompting: `granted`, `provisional` (iOS), `denied` or `notDetermined`.
- `pushToken()` answers the push token while notifications are allowed, otherwise null.
- `initialize` can be called again to apply a new configuration. Each call replaces the whole configuration, so pass every setting again, `baseUrl` included: a configuration without it goes to production, which starts a new installation there.

### Staging

To try your app against PlingBuddy's staging service, with an `applicationId` from staging, pass its URL:

```dart
await plingBuddy.initialize(const Configuration(
  applicationId: '<your staging application id>',
  baseUrl: PlingBuddy.stagingUrl, // https://staging.plingbuddy.com/
));
```

Switching between staging and production starts a new installation for the other service.

### Notifications while the app is open

```dart
await plingBuddy.initialize(const Configuration(
  applicationId: '<your application id>',
  showNotificationsInForeground: true,
));
```

Without it, each platform keeps its default: Android shows the service's notifications while the app is open, iOS hides them. `true` or `false` makes both behave the same. A hidden notification is reported to the service as suppressed.

### Users

The SDK works without users: a device without one belongs to an anonymous recipient.

```dart
await plingBuddy.login('user-42'); // the user signed in
await plingBuddy.logout();          // the user signed out
```

- `login` gives the anonymous recipient the external id, or, when another recipient already has it (the user signed in on another device first), moves the device to that recipient.
- `login` with another user moves the device to that user's recipient, and forgets the previous user's data. Logging out moves the device to a new anonymous recipient, so the previous user no longer receives its notifications.
- When the app knows its user at launch, pass it to `initialize(..., externalId: 'user-42')`, so the first request already names the user. `initialize` without an `externalId` keeps the stored user.
- If the application has identity verification turned on, give `Configuration` an `identityTokenProvider` that gets a token for the user from your own backend; the SDK asks when it needs one and waits at most 10 seconds. You can also pass one to `login`. Tokens are kept in memory only.
  - Throw when you can't get a token right now, for example when your backend answers a 5xx, the network fails or the request times out: the SDK asks again later.
  - Return null only when there's no token for this user. After the service refused a request for identity, that stops the sync until the next `login`, `logout` or `initialize`.

### Recipient data, tags and device properties

```dart
await plingBuddy.setRecipientData(const RecipientData(
  email: 'jane@example.com',
  country: 'DK',            // ISO 3166-1 alpha-2
  language: 'da',           // or a tag such as 'pt-BR'
  timezone: 'Europe/Copenhagen',
  metadata: {'plan': 'pro'},
));
await plingBuddy.setTags({'plan': 'pro', 'level': 3, 'beta': true});
await plingBuddy.removeTags(['beta']);
await plingBuddy.setDeviceProperties({'model': 'Pixel 9'});
```

- A text field (`email`, `country`, `language`, `timezone`) left null is unchanged, and `''` clears it.
- `metadata`, tags and device properties are merged into what the service has, so a key that's left out isn't removed; remove a tag with `removeTags`.
- Data is checked when it's passed in: at most 100 tags, keys of 1 to 64 characters, text values of at most 255 characters, a valid email, a two-letter country. Invalid data is reported and not stored.
- `initialize` also takes `recipientData` and `deviceProperties`, for data the app has at launch. Of the recipient data, only fields that changed since the last launch are sent.

### Notification preference

Users can choose in your app whether they want all notifications or only the required ones (receipts, security alerts and the like). Campaigns are marked required or promotional in the dashboard, and a promotional campaign leaves out every user who chose required only.

```dart
await plingBuddy.setNotificationPreference(NotificationPreference.required);
```

- It belongs to the user, like tags: when they're signed in on several devices, the last choice sent from any of them applies. A user the service was never told about gets all notifications.
- `RecipientData(notificationPreference: ...)` sets it too, also through `initialize`. But a preference passed to `initialize` is your choice for whoever is signed in at that launch, so it's sent again for the signed-in user at the next `initialize` after a login.
- Signing in from anonymous doesn't send the device's choice, so a user who already exists keeps theirs. To apply the choice made before signing in, call `setNotificationPreference` again after `login`.
- The SDK doesn't read the preference back from the service, so keep the value your settings screen shows yourself.

### Deleting the user

For your app's "delete my account" (GDPR's right to erasure, App Store guideline 5.1.1(v)), `deleteRecipient` erases the current user's recipient on the service: every device of theirs (this one and the others), the notifications sent to them and every event about them. It can't be undone.

```dart
final outcome = await plingBuddy.deleteRecipient();
if (outcome == DeletionOutcome.deleted) showAccountDeleted();
```

- It answers how the first attempt ended: `deleted` (the device then forgets the user and their data, and is anonymous), `pending` (it couldn't be sent yet, for example offline; the SDK keeps trying, also after a relaunch) or `refused` (the service won't delete it, or the device couldn't save the request; the user and their data stay as they were, the calls made meanwhile are applied, and the reported error says why).
- `pending` doesn't promise the deletion will go through: a later attempt can still be refused, for example with `identity_verification_required`, and that's reported to the error listener. Show the user that the deletion is pending, not that it's done.
- Before the device's first unlock after a restart, the SDK can't read its state yet: the call then answers `pending` and waits in memory until the unlock, so a restart before it loses the request.
- **A signed-in user can only be deleted when the application verifies identities**, since otherwise anyone who knows the external id could erase that user. Without it, the answer is `refused` with `identity_verification_required`, and your backend has to erase the user another way. An anonymous user can always be deleted.
- Calls made while the deletion is pending wait for it in memory and are applied after it. They aren't saved, so a relaunch before the deletion ends loses them; pass your user and data to `initialize` at every launch, as usual.
- The user's other devices aren't told: they register again with their next update, still signed in if your app keeps them so. Sign the user out there yourself.
- Erasing the user in your own backend is up to you; the SDK only erases what PlingBuddy holds.

### Country, language and time zone

With `fetchLocaleAndTimezone: true`, the SDK reads the recipient's country, language and time zone from the device, instead of the app setting them:

```dart
await plingBuddy.initialize(const Configuration(
  applicationId: '<your application id>',
  fetchLocaleAndTimezone: true,
));
```

- **Country:** the region of the device's language and region settings, such as `DK`, sent as the device reports it. The service ignores a region that isn't a country, such as `419` (Latin America).
- **Language:** the first language in the device's settings, or the one the user chose for this app, as a tag such as `da-DK`. The service keeps only the language, `da`, since the country covers the region.
- **Time zone:** the full IANA name, such as `Europe/Copenhagen`, never an abbreviation like `CET`.
- A field the app sets with `setRecipientData` is sent as given; only the others are filled in from the device. Clearing an app-set field gives it back to the device's value.
- They're sent with every update, so a new time zone after travelling, or a changed language, reaches the service the next time the app starts.
- Turning it off again stops sending them but doesn't clear what was sent.
- It's off by default. Turned on, the SDK collects this data itself; see [Privacy](#privacy).

### Errors

Nothing throws, so the SDK can't crash your app. Every call returns, and every error goes to `FlutterError.onError` with `library == 'plingbuddy'`, as a `PlingBuddyError` with a `code`, a `message`, the `field` it concerns if any, and `transient`:

- Errors that pass by themselves (`transient`: `unreachable`, `rate_limited`, `server_error`, and `access_denied`, a `401` or `403` from something between the app and the service, such as a proxy or firewall) are reported as `silent`, so by default they're only printed in debug builds. The SDK sends again by itself: after the wait the service asked for, or after 30 seconds, doubling up to 15 minutes.
- Everything else is reported normally, and is usually a mistake to fix in the app: `invalid_argument` (data the app passed in breaks a rule; `field` names it), `not_initialized` (a call before `initialize`), `invalid_application` (a wrong application id), `field_refused` and `external_id_refused` (the service refused a value), `request_refused`, `setup_error`, `identity_setup_error` and `identity_mismatch` (identity verification), `identity_verification_required` (`deleteRecipient` for a signed-in user without identity verification), `storage_error` and `permission_error`. On web and desktop, the plugin itself reports `unsupported_platform`.
- Errors never contain the device's credentials, push token or identity token.

To act on the errors yourself, wrap the handler that is already set, so a crash reporter that installed its own still gets every report. Set this after the crash reporter's setup:

```dart
final previousOnError = FlutterError.onError;
FlutterError.onError = (details) {
  if (details.library == 'plingbuddy' && !details.silent) {
    final error = details.exception;
    // E.g. error is PlingBuddyError && error.code == 'invalid_application'.
  }
  previousOnError?.call(details);
};
```

### Cleaning up

The SDK is one per process; every `PlingBuddy` instance talks to it. `dispose()` stops receiving its errors and identity token requests until the next call. The SDK itself keeps running.

## Events

The SDK tells the service what happens to its notifications and to the device, so the dashboard can show more than what was sent. Apps don't call anything for it.

| Event | Android | iOS |
|---|---|---|
| `received` | When the push arrives | In the [notification service extension](#ios-notification-service-extension), if the app has one |
| `displayed` | When the notification is posted | Shown while the app is open, or found in Notification Center when the app comes to the foreground, or tapped |
| `suppressed` | Notifications or the channel turned off, or hidden in the foreground | Hidden while the app is open |
| `opened` | Tapped | Tapped |
| `dismissed` | Swiped away or cleared | Not reported |
| `app_launched` | The app comes to the foreground for the first time since it was started, also after a launch in the background | Same |
| `app_resumed` | The app comes back to the foreground after being in the background | Same |
| `permission_granted`, `permission_denied` | The permission changed since the app last looked | Same, plus `permission_provisional` |
| `token_refreshed` | The push token changed | Same |

Each event is stored on the device first and sent right away. One that can't be sent, for example offline, is sent later, for up to 30 days. When the service rate limits them, they're kept and sent again once the wait it asked for has passed. Sending one twice is harmless.

Limits to know when reading the numbers:
- **iOS without an extension** reports no `received`.
- **iOS `displayed`** is missing for a notification shown while the app wasn't running and swiped away before the app next opened: iOS tells no app code about either, and Notification Center no longer has it.
- **iOS `dismissed`** isn't reported. iOS only reports a swipe for notifications with a category that asks for it.
- **`token_refreshed`** is reported when the SDK next reads the token (at launch, in the foreground, or after asking for permission), not when the platform issues it.

## Privacy

The SDK sends data to PlingBuddy, the notification service hosted by Zaur Labs, at the configured `baseUrl` (by default `https://app.plingbuddy.com/`). The service processes it on the app owner's behalf, as a service provider, to deliver the app's notifications. What the SDK does is documented in the native SDKs' READMEs and privacy manifests (`../android/README.md`, `../ios/README.md` and `../ios/Sources/*/PrivacyInfo.xcprivacy`), which this section follows.

**Collected automatically** once `initialize` is called:

| Data | Sent as | Platforms |
|---|---|---|
| Installation id, a random id the SDK makes for this install | the request path, `installation_id` | iOS, Android |
| Push token (APNs device token, FCM registration token) | `provider_token` | iOS, Android |
| App version | `app_version` | iOS, Android |
| OS name and version | `operating_system`, `operating_system_version` | iOS, Android |
| Whether notifications are allowed | `is_subscribed` | iOS, Android |
| APNs environment (`sandbox`/`production`) | `environment` | iOS |
| What happened to the service's notifications (received, shown, hidden, opened, dismissed) and when | [Events](#events) | iOS, Android |
| When the app was opened, permission changes and token refreshes | [Events](#events) | iOS, Android |
| Country, language and time zone, only with `fetchLocaleAndTimezone: true` | `country`, `language`, `timezone` | iOS, Android |

All of it is linked to the recipient and never used for tracking. The events are also used for analytics: the dashboard's numbers on how the app's notifications are received and opened.

**Provided by your app:** the external id, everything in `RecipientData` (email, country, language, time zone, metadata, notification preference), tags and device properties. You decide whether to send these, so you declare them. With `fetchLocaleAndTimezone: true` the country, language and time zone count as collected by the SDK instead.

**Kept on the device:** the SDK's state (the installation id and its secret, the configuration, the user and the data waiting to be sent) is one file, in Android's no-backup directory, and on iOS in the App Group (or else Application Support) in a directory excluded from backup, readable after the first unlock. It's never in `UserDefaults`, the keychain or a backup. A device-to-device transfer can still copy it, so the SDK notices a file made on another phone and starts a new installation, never using that phone's. Events wait in the same place until they're sent, for at most 30 days. On iOS the SDK also remembers which notifications it reported as shown. The installation's secret is a credential that only leaves the device in requests to the service, and isn't declared as collected data. The device id the SDK keeps to notice a state file copied from another phone (`ANDROID_ID`, `identifierForVendor`) is never sent, nor declared.

### App Store privacy label

The iOS SDK's pods ship privacy manifests (`PrivacyInfo.xcprivacy`) that declare the automatically collected data:
- The installation id and the push token as *Device ID*.
- The events of what the user did (opened a notification or the app, changed the permission) as *Product Interaction*, and the delivery receipts (received, shown, hidden) and token refreshes as *Other Usage Data*.
- The rest as *Other Data Types*, including the country, language and time zone `fetchLocaleAndTimezone` sends. They're the device's settings, not where it is, so they aren't *Coarse Location*.
- All linked to the user and not used for tracking. Everything is for *App Functionality*; the events also for *Analytics*.

The SDK uses no required-reason API. The extension's pod ships its own manifest, with the `received` event as *Other Usage Data*. Xcode includes them in the app's privacy report. Add the app-provided data you send to your app's own privacy details, for example *Email Address* or *User ID*.

### Google Play Data safety

Android has no SDK privacy manifest, so this table is the source for your Data safety form:

| Data | Suggested Play data type | Collected | Shared | Purpose |
|---|---|---|---|---|
| Installation id, push token | Device or other IDs | Yes | No¹ | App functionality |
| App version, OS name and version, notification state | App info and performance → Other app performance data | Yes | No¹ | App functionality |
| [Events](#events) of what the user did: notifications opened or dismissed, app opens, permission changes | App activity → App interactions | Yes | No¹ | App functionality, Analytics |
| [Events](#events) the system reports: notifications received, shown or hidden, push token refreshes | App activity → Other actions | Yes | No¹ | App functionality, Analytics |
| Country, language and time zone, only with `fetchLocaleAndTimezone: true` | Personal info → Other info² | Yes | No¹ | App functionality |

¹ The hosted notification service processes the data on the app's behalf, as a service provider, which Play doesn't count as sharing.

² They're the device's settings, not its physical location, so they aren't *Location → Approximate location*.

Users can have this data deleted: [`deleteRecipient`](#deleting-the-user) erases it on the service, for the form's data deletion question and App Store guideline 5.1.1(v).

When a notification has a picture, the device downloads it from the picture's URL, so the server hosting the picture sees the device's IP address, as with any web request.

Add the app-provided data you send, such as email or user id. Firebase Cloud Messaging has its own data practices; see Firebase's documentation for what to declare for it.

Both PlingBuddy URLs use `https`, so the data is encrypted in transit; the SDK refuses plain `http` except for a local development backend.

### Your privacy policy

Your app's privacy policy should say that this data is sent to PlingBuddy, the notification service hosted by Zaur Labs, which processes it on your behalf to deliver the app's notifications. With `fetchLocaleAndTimezone: true`, also name the country, language and time zone. Today the service stores them with the recipient and shows them to you in its dashboard; it doesn't yet use them to choose which notifications a user gets or when. Describe that use in your policy once you rely on it.

## License

MIT, see [LICENSE](LICENSE).
