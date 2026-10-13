# notification_backend

Flutter plugin that registers a device with the notification backend, the notification service Zaur Labs hosts for applications, and keeps the device's push token in sync.

- On iOS it uses APNs directly, with no Firebase.
- On Android it uses Firebase Cloud Messaging (FCM).

The plugin:
- asks the user for notification permission. If the user turned notifications off for good, it offers to open the app's settings instead.
- registers a *recipient* (the person using the app) and a *subscription* (this device and its push token) with the backend.
- sends the token again whenever it changes, when notifications are turned on or off in system Settings, and when the app or OS version changes.
- updates the subscription on every `init()`, even when nothing changed, so the service can see which devices are still in use.
- can move the device from one user to another, for example when users sign in and out.
- shows the service's notifications on Android, where they arrive as data messages that Android doesn't show by itself. See [Android notifications](#android-notifications).
- ships a helper for an optional iOS Notification Service Extension. See [iOS notification service extension](#ios-notification-service-extension).
- reports what happens to the service's notifications (received, shown, hidden, opened, dismissed) and to the device (app opened, permission changed, token refreshed). See [Events](#events).

Supported platforms: iOS 15+ and Android 7.0 (API 24)+. On other platforms `init()` reports an `UnsupportedError` (see [Errors](#errors)) and does nothing.

## Install

The package isn't on pub.dev. Depend on it from git:

```yaml
dependencies:
  notification_backend:
    git:
      url: https://github.com/Zaur-Labs-ApS/notification-sdks.git
      path: flutter/notification_backend
```

## iOS setup

1. In Xcode, add the **Push Notifications** capability to the Runner target. That gives the app the `aps-environment` entitlement APNs needs.
2. Use a provisioning profile with push enabled. APNs tokens only work in the environment that issued them, so the plugin reads `aps-environment` from the embedded profile and tells the service which one the token belongs to:
   - Development profiles (builds run from Xcode) and simulator builds report `sandbox`.
   - Ad hoc and enterprise profiles report `production`, as do builds without an embedded profile (App Store, TestFlight).

It works with both CocoaPods and Swift Package Manager.

### Notification delegate

iOS tells an app about a notification arriving while it's open, and about taps, through a single delegate on `UNUserNotificationCenter`. The plugin needs those calls, so when it registers it makes itself the delegate and passes everything that isn't the service's on to the delegate that was there before. Taps on the service's notifications are passed on too, so your own code still sees them.

Which setup you need depends on what else in your app uses that delegate:

| Your app | What to do |
|---|---|
| Nothing else uses the delegate | Nothing |
| `flutter_local_notifications`, or anything else that makes your `AppDelegate` the delegate | Nothing |
| Your own delegate, set after the plugin registered | [Let the plugin answer first](#your-own-delegate) |
| `firebase_messaging`, or another push SDK that takes over the delegate | [Use the AppDelegate setup](#other-push-sdks) |

#### Your own delegate

Setting the delegate yourself replaces the plugin's. Let the plugin answer for the service's notifications first:

```swift
import notification_backend

func userNotificationCenter(
  _ center: UNUserNotificationCenter,
  willPresent notification: UNNotification,
  withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
) {
  if NotificationBackendPlugin.handleWillPresent(notification, withCompletionHandler: completionHandler) { return }
  completionHandler([.banner, .list, .sound])  // other senders' notifications
}

func userNotificationCenter(
  _ center: UNUserNotificationCenter,
  didReceive response: UNNotificationResponse,
  withCompletionHandler completionHandler: @escaping () -> Void
) {
  if NotificationBackendPlugin.handleDidReceive(response, withCompletionHandler: completionHandler) { return }
  completionHandler()  // other senders' notifications
}
```

Both return `false`, without calling `completionHandler`, for notifications that aren't the service's.

#### Other push SDKs

Some push SDKs, such as `firebase_messaging`, take over the delegate when the app finishes launching, after this plugin registered, and pass every call on to the delegate they replaced. Their own notifications then reach this plugin, which has nothing to pass them on to and hides them. Without changes, **their notifications don't show while your app is open**. The service's notifications, taps and events keep working.

The fix is to make your `AppDelegate` the delegate before the plugins register. Neither this plugin nor `firebase_messaging` replaces a `FlutterAppDelegate`; it passes each call on to every plugin. Let this plugin answer for the service's notifications, and hand the rest to `super`, which reaches `firebase_messaging`:

```swift
import Flutter
import UIKit
import UserNotifications
import notification_backend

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
    if NotificationBackendPlugin.handleWillPresent(notification, withCompletionHandler: completionHandler) { return }
    super.userNotificationCenter(center, willPresent: notification, withCompletionHandler: completionHandler)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if NotificationBackendPlugin.handleDidReceive(response, withCompletionHandler: completionHandler) { return }
    super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
  }
}
```

If your app registers its plugins elsewhere, for example in `didInitializeImplicitFlutterEngine` with scenes, keep that and only add the first line of `didFinishLaunchingWithOptions` and the two overrides. The service's notifications never reach `firebase_messaging` this way, so its `onMessage` and `onMessageOpenedApp` don't see them. Its own notifications are presented as you set with `setForegroundNotificationPresentationOptions`.

## iOS notification service extension

Optional. Notifications show without it, but then the service never learns that they arrived.

A Notification Service Extension is a small separate program in your app that iOS runs for each push before showing it. The service's pushes ask for it (`"mutable-content": 1`) and carry a `notification_id`. The SDK's helper, `NotificationBackendExtension`, shows them unchanged and tells the service the notification was received, which only an extension can do while the app isn't running. It waits for that for at most 3 seconds before handing the notification to iOS; what isn't sent by then is sent when the app next opens.

A Flutter plugin can't add an extension to your app, so you add it in Xcode. The helper doesn't depend on Flutter, which extensions can't link. The extension reads this device's subscription from an *App Group*, a storage area your app and its extension share, where the plugin keeps it up to date.

1. **Add the target.** Open `ios/Runner.xcworkspace`, choose *File → New → Target… → Notification Service Extension* and name it, for example, `NotificationService`. Set its deployment target to iOS 15 or later. If Xcode offers to activate the new scheme, choose *Cancel* to stay on Runner.
2. **Fix the build order.** In the Runner target's *Build Phases*, drag *Embed Foundation Extensions* above *Thin Binary*. Otherwise Xcode reports a cycle inside Runner.
3. **Match the app's version.** iOS requires an extension to have its app's version and build number.
   - In the extension's build settings, set *Marketing Version* (`MARKETING_VERSION`) to `$(FLUTTER_BUILD_NAME)` and *Current Project Version* (`CURRENT_PROJECT_VERSION`) to `$(FLUTTER_BUILD_NUMBER)`.
   - These come from `Flutter/Generated.xcconfig`, so give the extension an xcconfig per build configuration that includes it, and set each one as the configuration's base in the project's *Info* tab.
   - With CocoaPods, include the extension's Pods xcconfig too. For `Debug`:

     ```
     #include? "../Pods/Target Support Files/Pods-NotificationService/Pods-NotificationService.debug.xcconfig"
     #include "../Flutter/Generated.xcconfig"
     ```

     Do the same for `Release` and `Profile`.
4. **Add an App Group.** In *Signing & Capabilities*, add the *App Groups* capability to **both** the Runner and the extension target, with the same group, for example `group.com.example.myapp`.
5. **Tell the SDK the group.** Add the key `NotificationBackendAppGroup`, with the group id as its value, to **both** `Runner/Info.plist` and the extension's `Info.plist`.
6. **Link the helper.**
   - With CocoaPods, add the extension target to `ios/Podfile`, outside the `Runner` target so it doesn't get Flutter, then run `flutter build ios --config-only` or `pod install`:

     ```ruby
     target 'NotificationService' do
       use_frameworks!

       pod 'notification_backend_extension', :path => '.symlinks/plugins/notification_backend/ios'
     end
     ```

   - With Swift Package Manager, run `flutter build ios --config-only` first, so Xcode knows the plugin's package. Then, in the extension target's *General → Frameworks and Libraries*, click *+* and add `notification-backend-extension`.
7. **Forward pushes to the helper.** Replace the extension's `NotificationService.swift` with:

   ```swift
   import UserNotifications
   import notification_backend_extension

   class NotificationService: UNNotificationServiceExtension {
     private let notificationBackend = NotificationBackendExtension()

     override func didReceive(
       _ request: UNNotificationRequest,
       withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
     ) {
       if !notificationBackend.didReceive(request, withContentHandler: contentHandler) {
         // Not from the notification service; handle other senders' pushes here.
         contentHandler(request.content)
       }
     }

     override func serviceExtensionTimeWillExpire() {
       notificationBackend.serviceExtensionTimeWillExpire()
     }
   }
   ```

   `didReceive` returns false, without calling `contentHandler`, for pushes without a `notification_id`, so an extension that also serves other senders keeps handling theirs.

To check it, run the app on a device, put it in the background and send a test notification from the dashboard. It should show as before, and the dashboard should count it as received. In Console.app, select the device and filter on the process name of the extension to see it run.

If `NotificationBackendAppGroup` is missing, the plugin doesn't share anything, and the extension still shows the notification but reports nothing. If the key is set but the App Group isn't in a target's capabilities or provisioning profile, that target logs `notification_backend: can't open the App Group …` once per process.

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

Without Firebase set up, the plugin still runs, but never gets a token.

The plugin's manifest already declares `INTERNET` and `POST_NOTIFICATIONS`, so the app needs no permission entries of its own.

On Android 13+, the system permission prompt only appears for apps that target API 33 or higher. For apps that target lower, Android shows its own prompt when the app creates its first notification channel; `askForPermission()` then shows the Settings dialog instead.

## Android notifications

The notification service sends Android *data messages*, which Android doesn't show by itself. The plugin's messaging service shows them, also while the app is in the background or not running. It needs no setup, unless the app uses `firebase_messaging` (see below).

- **Duplicates:** every notification has an id. The service may send a notification again when it didn't hear back from FCM, and a copy of one the device already received isn't shown again, even if the user dismissed the first.
- **Turned off:** nothing is shown while notifications, or the plugin's channel, are turned off for the app.
- **In the foreground:** shown, unless `init()` was given `showNotificationsInForeground: false`.
- **Pictures:** a notification with a picture shows it when expanded. The picture is downloaded over https only, at most 5 MB and within 5 seconds; otherwise the notification is shown without it.
- **Tapping** opens the app's launch activity, with the notification's id in the `dk.zaur.notification_backend.notification_id` intent extra. A running app gets the intent in `onNewIntent`, and native activities on top of the launch activity are closed. The plugin reports the tap when that activity is a Flutter activity.
- **Only the service's messages** are shown: those whose `data` has a `notification_id`. Messages from other senders, including ones with a `notification` block, are left to the app.

### Channel, icon and colour

The plugin posts to one notification channel, `notification_backend_default`, named "Notifications" (translated to Danish, Swedish, Norwegian, Finnish and German) with high importance: a heads-up banner with sound. It's created once the user allows notifications through `askForPermission()`, or else with the first notification. After that, only the user can change its importance, in the system settings.

To change the name, the small icon or the accent colour, define a resource with the same name in your app's `android/app/src/main/res/`:

```xml
<!-- values/strings.xml, plus values-da/strings.xml etc. for translations -->
<string name="notification_backend_channel_name">News</string>

<!-- values/colors.xml; the default, transparent, means no accent colour -->
<color name="notification_backend_color">#FF1E88E5</color>
```

The small icon is `drawable/notification_backend_ic_notification`, a white bell by default. Replace it with a vector drawable of the same name in `res/drawable/` (in Android Studio: *New → Vector Asset*). Android draws only the icon's shape, from its transparency, so it must be white on transparent; a full-colour launcher icon shows as a white square.

### Using firebase_messaging too

Android delivers FCM messages to only one messaging service per app. The `firebase_messaging` plugin declares one too, with the same priority as this plugin's, so either may get them: if it's `firebase_messaging`'s, the service's notifications are never shown.

`firebase_messaging` receives messages for its Dart handlers through a separate broadcast receiver, and uses its service only for `onTokenRefresh`. So declare one service in your app that does both: it extends `firebase_messaging`'s service and passes messages to this plugin. In `android/app/src/main/kotlin/<your package>/AppMessagingService.kt`:

```kotlin
package <your package>

import com.google.firebase.messaging.RemoteMessage
import dk.zaur.notification_backend.NotificationBackendMessaging
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService

class AppMessagingService : FlutterFirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        NotificationBackendMessaging.handleMessage(this, message)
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
            android:name="dk.zaur.notification_backend.NotificationBackendMessagingService"
            tools:node="remove" />
        <service
            android:name="io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService"
            tools:node="remove" />
    </application>
</manifest>
```

This was checked against `firebase_messaging` 15.2.10. The service's messages also reach your `onMessage` and `onBackgroundMessage` handlers. If those show notifications themselves, skip messages whose `data` has a `notification_id`, or users get them twice.

Any other SDK with its own messaging service works the same way: call `NotificationBackendMessaging.handleMessage(context, message)` from the one service you keep. It blocks while a picture loads, so call it from `onMessageReceived` or another background thread. It returns `false` for a message that isn't the service's, or has no title or body, which the plugin left alone.

## Usage

Zaur Labs provides your application's `applicationId` and the service's URL, which you pass as `baseUrl`. The examples below use a placeholder for the URL.

```dart
import 'package:notification_backend/notification_backend.dart';

final notificationBackend = NotificationBackend();

// At startup. Without an externalId the device keeps whichever user it
// belongs to; on first launch an anonymous recipient is registered.
await notificationBackend.init(
  applicationId: '<your application id>',
  baseUrl: '<service URL provided by Zaur Labs>',
);

// When the app wants to offer notifications. Returns whether the device is subscribed.
final subscribed = await notificationBackend.askForPermission(
  // Optional texts for the dialog shown when notifications were turned off before.
  settingsTitle: 'Notifications are off',
  settingsMessage: 'Open Settings to turn them on.',
  settingsOpenButton: 'Open Settings',
  settingsCancelButton: 'Not now',
);
```

### Notifications while the app is open

```dart
await notificationBackend.init(
  applicationId: '<your application id>',
  baseUrl: '<service URL provided by Zaur Labs>',
  showNotificationsInForeground: true,
);
```

Without it, each platform keeps its default: Android shows the service's notifications while the app is open, iOS hides them. `true` or `false` makes both behave the same. A hidden notification is reported to the service as suppressed. The choice applies until the next `init()`, which sends it again.

### Users

Pass the app's own user id as `externalId` once it's known:

```dart
await notificationBackend.init(
  applicationId: '<your application id>',
  baseUrl: '<service URL provided by Zaur Labs>',
  externalId: 'user-42',
  recipientData: RecipientData(
    email: 'jane@example.com',
    countryCode: 'DK',        // ISO 3166-1 alpha-2
    language: 'da',           // or a tag such as 'pt-BR'
    timezone: 'Europe/Copenhagen',
    metadata: {'plan': 'pro'},
  ),
);
```

- An `externalId` on a device without one (the user signed in) is added to its anonymous recipient, which keeps the device. If another recipient already has that `externalId`, for example because the user signed in on another device first, the device moves to that recipient instead.
- A different `externalId` from the one the device was registered with (another user signed in) moves the device to that user's recipient. The previous user's recipient isn't renamed.
- A null `externalId` keeps the current user, or the one an earlier `init()` on the same instance named.
- If attaching the device to the user fails, the device stays with its recipient as it was. The plugin tries again by itself (see [Errors](#errors)), and `askForPermission()`, the sync on resume and the next `init()` try again before sending anything, so nothing is recorded for the previous user meanwhile.
- `logout()` moves the device to a new anonymous recipient, so the previous user no longer receives its notifications and the device stays reachable.
- If `logout()` fails, the plugin remembers it, also across launches. It tries again by itself, and the next `init()`, `askForPermission()` or sync on resume finishes the logout before sending anything. An `init()` with an `externalId` replaces it, since moving to that user also leaves the previous one.

```dart
await notificationBackend.logout();
```

### Country, language and time zone

Pass `fetchUserLocaleAndTimezone: true` to have the plugin read the recipient's country, language and time zone from the device, instead of filling them into `RecipientData` yourself:

```dart
await notificationBackend.init(
  applicationId: '<your application id>',
  baseUrl: '<service URL provided by Zaur Labs>',
  fetchUserLocaleAndTimezone: true,
);
```

- **Country:** the region of the device's language and region settings, as an ISO 3166-1 alpha-2 code such as `DK`. A region that isn't a country, such as `419` (Latin America), isn't sent.
- **Language:** the first language in the device's settings, or the one the user chose for this app, as a tag such as `da-DK`. The service keeps only the language, `da`, since the country covers the region. Every language is accepted, not only the ones the app is translated into.
- **Time zone:** the full IANA name, such as `Europe/Copenhagen`, never an abbreviation like `CET`.
- A field you set in `RecipientData` is sent as given; only the ones left null are filled in from the device.
- They're read on every `init()`, so a new time zone after travelling, or a changed language, reaches the service the next time the app starts. The anonymous recipient `logout()` moves the device to gets them too.
- If reading them fails, the error goes to `FlutterError.onError` and the recipient is sent without them.
- Turning it off again stops sending them but doesn't clear what was sent: fields left out are kept by the service.
- It's off by default. Turned on, the plugin collects this data itself; see [Privacy](#privacy).

### Device properties

```dart
await notificationBackend.init(
  applicationId: '<your application id>',
  baseUrl: '<service URL provided by Zaur Labs>',
  subscriptionData: SubscriptionData(deviceProperties: {'model': 'Pixel 9'}),
);
```

These are sent with every subscription update until the next `init()`, and sent again on their own when they change. `init()` is safe to call again to send changed `recipientData` or `subscriptionData`.

The backend merges `metadata` and `deviceProperties` into what it already has, so leaving a key out doesn't remove it.

### Errors

The plugin never throws, so it can't crash your app. `init()`, `askForPermission()`, `logout()` and `getToken()` always return, and every error goes to `FlutterError.onError` with `library == 'notification_backend'`, where apps usually log or report errors:

- Being offline and being rate limited by the service happen in normal use, so they're reported as `silent`. By default they're only printed in debug builds.
- A server error from the service (HTTP 5xx) is reported normally. It's the service's, not the app's, and the plugin sends the write again by itself.
- Everything else is reported normally too, and is a mistake to fix in the app: a wrong application id (`NotificationBackendException.isInvalidApplication`), another refusal from the service, or calling `askForPermission()` or `logout()` before `init()` (a `StateError`).
- `askForPermission()` still returns whether permission was granted when sending the subscription failed. It returns false if `init()` was never called.
- If the user granted permission, the plugin sends the subscription again by itself. A denial that couldn't be sent isn't sent again: without a push token there's nothing to find the device by. The service learns about the device only when the app calls `askForPermission()` again at a later point, for example the next time the user reaches the place where the app offers notifications. The system won't prompt again after a denial, so that call shows the dialog offering the app's settings.
- `getToken()` returns null if the native side fails.

The plugin sends a failed write again by itself while the app runs. It sends what the latest `init()` asked for, not an older call's values:

- Within one call, it retries a transient failure once or twice, and recovers from records the service no longer knows.
- The service rate limits requests and answers how long to wait. It's a `NotificationBackendException` with `isRateLimited` and `retryAfter`. The plugin sends nothing more of that kind until the wait has passed, then sends again.
- When the service can't be reached or has a server error, it tries again after 30 seconds, then waits twice as long each time, up to 15 minutes.
- A refusal that would happen again, such as a wrong application id, isn't sent again.
- When the app comes back to the foreground, the plugin finishes a sign-in or logout that failed and sends the subscription if it changed. The recipient's data waits for the plugin's next try or the next `init()`.

To act on the errors yourself, wrap the handler that is already set, so a crash reporter that installed its own still gets every report. Set this after the crash reporter's setup:

```dart
final previousOnError = FlutterError.onError;
FlutterError.onError = (details) {
  if (details.library == 'notification_backend' && !details.silent) {
    // E.g. (details.exception as NotificationBackendException).isInvalidApplication
    // for a wrong application id.
  }
  previousOnError?.call(details);
};
```

### Cleaning up

`dispose()` stops the resume sync, stops the plugin sending failed writes and events again by itself, and closes the HTTP client the instance created. A write still running when it's called isn't sent again if it fails. Call `init()` again before using the instance after that.

You can also pass your own `http.Client` (`NotificationBackend(httpClient: ...)`), along with `requestTimeout` and `retryDelays`.

## Events

The plugin tells the service what happens to its notifications and to the device, so the dashboard can show more than what was sent. Apps don't call anything for it.

| Event | Android | iOS |
|---|---|---|
| `received` | When the push arrives | In the [notification service extension](#ios-notification-service-extension), if the app has one |
| `displayed` | When the notification is posted | Shown while the app is open, or found in Notification Center when the app opens, or tapped |
| `suppressed` | Notifications or the channel turned off, or hidden in the foreground | Hidden while the app is open |
| `opened` | Tapped | Tapped |
| `dismissed` | Swiped away or cleared | Not reported |
| `app_opened` | App launched or back from the background | Same |
| `permission_granted`, `permission_denied` | The permission changed since the app last looked | Same, plus `permission_provisional` |
| `token_refreshed` | The push token changed | Same |

Each event is stored on the device first and sent right away. One that can't be sent, for example offline, is sent the next time the app starts or comes back to the foreground, for up to 30 days. When the service rate limits them, they're kept and sent again once the wait it asked for has passed. Sending one twice is harmless.

Limits to know when reading the numbers:
- **iOS without an extension** reports no `received`.
- **iOS `displayed`** is missing for a notification shown while the app wasn't running and swiped away before the app next opened: iOS tells no app code about either, and Notification Center no longer has it.
- **iOS `dismissed`** isn't reported. iOS only reports a swipe for notifications with a category that asks for it.
- **Android `opened`** is only reported when the tap opens a Flutter activity.
- **`token_refreshed`** is reported when the app starts or comes back to the foreground, not when the platform issues the token.

## Privacy

The plugin sends data to the notification service Zaur Labs hosts, at `baseUrl`. The service processes it on the app owner's behalf, as a service provider, to deliver the app's notifications. The data falls into two groups.

**Collected automatically** once `init()` is called. The SDK declares this itself on iOS:

| Data | Sent as | Platforms |
|---|---|---|
| Push token (APNs device token, FCM registration token) | `provider_token` | iOS, Android |
| App version | `app_version` | iOS, Android |
| OS name and version | `operating_system`, `operating_system_version` | iOS, Android |
| Whether notifications are allowed | `is_subscribed` | iOS, Android |
| APNs environment (`sandbox`/`production`) | `environment` | iOS |
| What happened to the service's notifications (received, shown, hidden, opened, dismissed) and when | [Events](#events) | iOS, Android |
| When the app was opened, permission changes and token refreshes | [Events](#events) | iOS, Android |
| Country, language and time zone, only with `fetchUserLocaleAndTimezone: true` | `country`, `language`, `timezone` | iOS, Android |

All of it is linked to the recipient and never used for tracking. The events are also used for analytics: the dashboard's numbers on how the app's notifications are received and opened.

**Provided by your app:** `externalId`, everything in `RecipientData` (email, country, language, time zone, metadata) and `SubscriptionData.deviceProperties`. You decide whether to send these, so you declare them. With `fetchUserLocaleAndTimezone: true` the country, language and time zone count as collected by the plugin instead.

**Kept on the device:** with an App Group set up for the [notification service extension](#ios-notification-service-extension), the plugin stores the application id, the service URL and this device's subscription id there, so the extension can read them. On Android it keeps the same three in the app's private storage, so the plugin can use them while the app isn't running. Events wait in the app's storage (the App Group on iOS) until they're sent, for at most 30 days, and are excluded from backups. On iOS the plugin also remembers which notifications it reported as shown. Nothing new is sent off the device for this.

### App Store privacy label

The plugin ships a privacy manifest (`PrivacyInfo.xcprivacy`) that declares the automatically collected data:
- The push token as *Device ID*.
- The events of what the user did (opened a notification or the app, changed the permission) as *Product Interaction*, and the delivery receipts (received, shown, hidden) and token refreshes as *Other Usage Data*.
- The rest as *Other Data Types*, including the country, language and time zone `fetchUserLocaleAndTimezone` sends. They're the device's settings, not where it is, so they aren't *Coarse Location*.
- All linked to the user and not used for tracking. Everything is for *App Functionality*; the events also for *Analytics*.
- Its use of `UserDefaults` in the App Group shared with the extension, a required-reason API, with reason `1C8F.1`.

The extension helper ships its own manifest, with the same `UserDefaults` entry and the `received` event as *Other Usage Data*, for *App Functionality* and *Analytics*. Xcode includes both in the app's privacy report. All of this data goes to the hosted notification service, which uses it to deliver the app's notifications and to show the app owner how they perform. Add the app-provided data you send to your app's own privacy details, for example *Email Address* or *User ID*.

### Google Play Data safety

Android has no SDK privacy manifest, so this table is the source for your Data safety form:

| Data | Suggested Play data type | Collected | Shared | Purpose |
|---|---|---|---|---|
| Push token | Device or other IDs | Yes | No¹ | App functionality |
| App version, OS name and version, notification state | App info and performance → Other app performance data | Yes | No¹ | App functionality |
| [Events](#events) of what the user did: notifications opened or dismissed, app opens, permission changes | App activity → App interactions | Yes | No¹ | App functionality, Analytics |
| [Events](#events) the system reports: notifications received, shown or hidden, push token refreshes | App activity → Other actions | Yes | No¹ | App functionality, Analytics |
| Country, language and time zone, only with `fetchUserLocaleAndTimezone: true` | Personal info → Other info² | Yes | No¹ | App functionality |

¹ The hosted notification service processes the data on the app's behalf, as a service provider, which Play doesn't count as sharing.

² They're the device's settings, not its physical location, so they aren't *Location → Approximate location*.

When a notification has a picture, the device downloads it from the picture's URL, so the server hosting the picture sees the device's IP address, as with any web request.

Add the app-provided data you send, such as email or user id. Firebase Cloud Messaging has its own data practices; see Firebase's documentation for what to declare for it.

Use the `https` URL Zaur Labs provides, so the data is encrypted in transit.

### Your privacy policy

Your app's privacy policy should say that this data is sent to the notification service Zaur Labs hosts, which processes it on your behalf to deliver the app's notifications. With `fetchUserLocaleAndTimezone: true`, also name the country, language and time zone. Today the service stores them with the recipient and shows them to you in its dashboard; it doesn't yet use them to choose which notifications a user gets or when. Describe that use in your policy once you rely on it.

## License

MIT, see [LICENSE](LICENSE).
