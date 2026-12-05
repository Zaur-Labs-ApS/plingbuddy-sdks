# Real-push checklist

The tests use fakes for the backend, FCM and APNs. This checklist covers what only real devices and the real service show. Run it before a release, and after a change to notifications, the notification delegate, the extension or the state file.

Tick each step on both platforms unless it says otherwise. Use the staging service (`PlingBuddy.stagingUrl` / `STAGING_URL`), or a local backend. A finding is fixed with a test where one can reproduce it; this list doesn't replace them.

## Setup

- [ ] An application on the service with both connections: `firebase` (FCM) and `apple` (APNs).
- [ ] Android: `android/example/google-services.json` and `flutter/example/android/app/google-services.json` for the example's `applicationId`, kept out of git.
- [ ] iOS: a physical iPhone. In Xcode, select your team for the app and its Notification Service Extension, so that the push and App Group entitlements are signed. The simulator gets no real APNs token.
- [ ] Device tests pass on an emulator: `cd android && ./gradlew :plingbuddy-android:connectedDebugAndroidTest`.

## Registration

- [ ] A fresh install, started from the launcher: one installation appears in the Django admin, anonymous, with `app_version`, `operating_system` and `operating_system_version` filled in.
- [ ] Asking for permission and granting it: the installation gets a `provider_token` and `is_subscribed`; iOS also gets `environment` `sandbox` for a development build.
- [ ] Denying it, then allowing it in the system Settings and returning to the app: the next check-in sends the token.
- [ ] Sign in: the installation moves to the user's recipient. Sign out: it moves to a new anonymous recipient.
- [ ] Killing the app and opening it again: exactly one check-in, and no new installation.

## Pushes

Send a test from the dashboard (*Send test now* to the device's test devices) for each step.

- [ ] App in the background: the notification shows with its title and body. A `received` event arrives (on iOS, from the extension) and a `displayed` event follows.
- [ ] App in the foreground: hidden by default on iOS and shown on Android. Shown on both with `showNotificationsInForeground: true`. A hidden one is reported `suppressed`.
- [ ] Tapping it opens the app and reports `opened`, including a tap that launches the app from a killed state.
- [ ] Android: swiping it away reports `dismissed`.
- [ ] Android: the same push delivered twice (resend the campaign quickly) shows once.
- [ ] iOS: a push while the device is locked still reports `received` from the extension.

## State and edge cases

- [ ] iOS: restart the device and let a push arrive before the first unlock (protected data). After unlocking, the app's calls from that launch reach the service, and the installation is the same one.
- [ ] Android: restart the device and send a push before the first unlock. The SDK's messaging service isn't direct boot aware, so nothing shows until the unlock; then it shows once, and the installation is the same one.
- [ ] Airplane mode: events wait, and are sent when the network is back.
- [ ] Android: a backup and restore, or a device-to-device transfer, to a second phone starts a new installation there, never a shared one.

## Flutter

Run the Registration and Pushes steps again with the Flutter example (`flutter/example`), then these, which only the plugin's wiring shows:

- [ ] iOS: a tap on a notification that launches the killed app is reported `opened` once, not twice. It arrives through the scene connection as well as the delegate.
- [ ] iOS: with `firebase_messaging` added and the AppDelegate setup from `docs/flutter/ios-setup.md`, a PlingBuddy push still follows `showNotificationsInForeground`, and a Firebase notification still shows in the foreground.
- [ ] Android: a tap that starts the app, and a tap while it's open (`onNewIntent`), are each reported `opened` once.
- [ ] Signing in with an `identityTokenProvider` on an application with identity verification: the provider is called from Dart, and the installation moves to the user.
