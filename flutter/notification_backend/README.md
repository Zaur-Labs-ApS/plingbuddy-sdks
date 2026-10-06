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

Supported platforms: iOS 15+ and Android 7.0 (API 24)+. Other platforms throw `UnsupportedError`.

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
    language: Languages.da,
    timezone: 'Europe/Copenhagen',
    metadata: {'plan': 'pro'},
  ),
);
```

- An `externalId` on a device without one (the user signed in) is added to its anonymous recipient, which keeps the device. If another recipient already has that `externalId`, for example because the user signed in on another device first, the device moves to that recipient instead.
- A different `externalId` from the one the device was registered with (another user signed in) moves the device to that user's recipient. The previous user's recipient isn't renamed.
- A null `externalId` keeps the current user, or the one an earlier `init()` on the same instance named.
- If attaching the device to the user fails, `init()` throws and the device stays with its recipient as it was. `askForPermission()`, the sync on resume and the next `init()` try again before sending anything, so nothing is recorded for the previous user meanwhile.
- `logout()` moves the device to a new anonymous recipient, so the previous user no longer receives its notifications and the device stays reachable.
- If `logout()` fails, the plugin remembers it, also across launches. The next `init()`, `askForPermission()` or sync on resume finishes the logout before sending anything. An `init()` with an `externalId` replaces it, since moving to that user also leaves the previous one.

```dart
await notificationBackend.logout();
```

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

- `init()`, `askForPermission()` and `logout()` throw `NotificationBackendException` when the backend refuses a request or can't be reached:
  - `statusCode` is null when nothing answered (offline, timeout).
  - `errors` holds the backend's error body, with `hasErrorFor('field')` to check a field.
  - `isInvalidApplication` means the application id is wrong, which is a configuration error.
- Before giving up, the plugin retries transient failures once or twice, and recovers from records the backend no longer knows.
- `askForPermission()` and `logout()` throw `StateError` if `init()` was never called. If `init()` failed, call it again.
- The token sync that runs when the app resumes has no caller to report to, so its errors go to `FlutterError.onError` with `library == 'notification_backend'`. An unreachable backend is reported as `silent`, so by default it's only printed in debug builds.

```dart
try {
  await notificationBackend.init(applicationId: id, baseUrl: url);
} on NotificationBackendException catch (error) {
  if (error.isInvalidApplication) {
    // Wrong application id.
  }
  // Otherwise try again later, e.g. on the next launch.
}
```

### Cleaning up

`dispose()` stops the resume sync and closes the HTTP client the instance created. Call `init()` again before using the instance after that.

You can also pass your own `http.Client` (`NotificationBackend(httpClient: ...)`), along with `requestTimeout` and `retryDelays`.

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

All of it is linked to the recipient, used only to deliver notifications, and never used for tracking.

**Provided by your app:** `externalId`, everything in `RecipientData` (email, country, language, time zone, metadata) and `SubscriptionData.deviceProperties`. You decide whether to send these, so you declare them.

### App Store privacy label

The plugin ships a privacy manifest (`PrivacyInfo.xcprivacy`) that declares the automatically collected data:
- The push token as *Device ID*.
- The rest as *Other Data Types*.
- Both linked to the user, not used for tracking, for *App Functionality*.

Xcode includes it in the app's privacy report. All of this data goes to the hosted notification service, which uses it only to deliver the app's notifications. Add the app-provided data you send to your app's own privacy details, for example *Email Address* or *User ID*.

### Google Play Data safety

Android has no SDK privacy manifest, so this table is the source for your Data safety form:

| Data | Suggested Play data type | Collected | Shared | Purpose |
|---|---|---|---|---|
| Push token | Device or other IDs | Yes | No¹ | App functionality |
| App version, OS name and version, notification state | App info and performance → Other app performance data | Yes | No¹ | App functionality |

¹ The hosted notification service processes the data on the app's behalf, as a service provider, which Play doesn't count as sharing.

Add the app-provided data you send, such as email or user id. Firebase Cloud Messaging has its own data practices; see Firebase's documentation for what to declare for it.

Use the `https` URL Zaur Labs provides, so the data is encrypted in transit.

## License

MIT, see [LICENSE](LICENSE).
