# plingbuddy_example

A small app for trying the PlingBuddy Flutter SDK (`plingbuddy`) against PlingBuddy, the notification service hosted by Zaur Labs.

- It starts the SDK on launch, without an external id.
- It asks for notification permission and shows the push token.
- An "External id" field with "Sign in" and "Log out" buttons calls `login` and `logout`, which move the device between users.
- "Delete recipient" calls `deleteRecipient` and shows how it ended: the service erases the user and their devices, and the device starts over anonymous.
- The SDK never throws, so the screen shows what was asked for. Errors are printed in the debug console, and the SDK sends again by itself.

## Run it

```sh
flutter run \
  --dart-define=BACKEND_URL=https://staging.plingbuddy.com/ \
  --dart-define=APPLICATION_ID=<application id provided by Zaur Labs>
```

- `BACKEND_URL` is the service's URL: `https://staging.plingbuddy.com/` for staging or `https://app.plingbuddy.com/` for production. It defaults to `http://localhost:8000`, a local development instance of the service for working on the SDK; an Android emulator reaches that at `http://10.0.2.2:8000`.
- `APPLICATION_ID` defaults to an application in that local development instance.

## Getting real tokens

- **Android:** put your Firebase `google-services.json` in `android/app/`. The Google services Gradle plugin is applied only when that file exists, so the app also builds without it, but then gets no token. The file is gitignored; don't commit it.
- **iOS:** run on a device, with a provisioning profile that has the Push Notifications capability. The project sets no development team, so first select your own for the Runner target under *Signing & Capabilities* in Xcode. The simulator reports the `development` APNs environment.

## Tests

```sh
flutter test                    # widget tests, with the plugin's channels faked
flutter test integration_test   # on a device or simulator, against the real plugin
```
