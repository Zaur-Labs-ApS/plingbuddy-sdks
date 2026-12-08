---
description: "Use the PlingBuddy Flutter plugin: initialize it, ask for notification permission, read the push token, use staging and show notifications in the app."
---

# Usage

The `applicationId` is your application's id, from its settings page in the dashboard ([Getting started](../getting-started.md#4-find-the-application-id)). The SDK talks to PlingBuddy's production service unless the configuration names another `baseUrl` (see [Staging](#staging)).

```dart title="Dart"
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

- Once notifications are allowed, the SDK gets the push token itself. On iOS it registers for remote notifications, so don't call `registerForRemoteNotifications()` in your `AppDelegate`; the plugin forwards the APNs callbacks.
- `permissionStatus()` reads the permission without prompting: `granted`, `provisional` (iOS), `denied` or `notDetermined`.
- `pushToken()` answers the push token while notifications are allowed, otherwise null; it gives up after 15 seconds without one.
- `initialize` can be called again to apply a new configuration. Each call replaces the whole configuration, so pass every setting again, `baseUrl` included: a configuration without it goes to production, which starts a new installation there and forgets the stored user and data (see [Concepts](../concepts.md#application-and-environments)).
- `baseUrl` defaults to `PlingBuddy.productionUrl`. It must be `https`, except for a local development server (`localhost` or a private address). A configuration with a blank `applicationId` or an invalid `baseUrl` is reported as `invalid_argument` and the whole call is ignored: the SDK keeps the configuration it had, except the identity token provider, which the plugin takes from every call.

## Check that it works

The SDK logs nothing when registering succeeds. It logs errors (see [Errors](errors.md)) and a few notices, marked `plingbuddy` in the device log, such as its state not being readable yet; read those too when something doesn't work. To check that the device registered, allow notifications on it, then open your application's **Recipients** in the dashboard:

- For a signed-in user, search for their external id.
- For an anonymous user, look at the top of the list, which is sorted by when each recipient was last seen. If other devices use the application too, sign in with an external id and search for it instead.

Open the recipient's device: **Last seen** is when the app last checked in. On iOS, its **Environment** has to match the Apple connection's, or no notification reaches it ([Getting started](../getting-started.md#3-add-the-connections)). Then add it as a test device and send a test notification.

## Staging

To try your app against PlingBuddy's [staging service](../getting-started.md#staging), with the `applicationId` of your application there, pass its URL:

```dart title="Dart"
await plingBuddy.initialize(const Configuration(
  applicationId: '<your staging application id>',
  baseUrl: PlingBuddy.stagingUrl, // https://staging.plingbuddy.com/
));
```

Switching between staging and production starts a new installation for the other service.

## Notifications while the app is open

```dart title="Dart"
await plingBuddy.initialize(const Configuration(
  applicationId: '<your application id>',
  showNotificationsInForeground: true,
));
```

Without it, each platform keeps its default: Android shows the service's notifications while the app is open, iOS hides them. `true` or `false` makes both behave the same. A hidden notification is reported to the service as suppressed.

## Cleaning up

The SDK is one per process; every `PlingBuddy` instance talks to it. `dispose()` stops receiving its errors and identity token requests until the next call. The SDK itself keeps running.

