## 1.1.0

Released 2026-12-06.

* Published on Maven Central as `com.plingbuddy:plingbuddy-android`; the group was `dk.zaur` before. The Kotlin package stays `dk.zaur.plingbuddy.sdk`.
* `firebase-messaging` is an `api` dependency, since `PlingBuddyMessaging.handleMessage` takes its `RemoteMessage`.
* The app coming to the foreground is reported as `app_launched` the first time in the process, also after a launch in the background, and as `app_resumed` after that, instead of `app_opened`.

## 1.0.0

Released 2026-11-11.

* The PlingBuddy Android SDK: registers the device with PlingBuddy, the hosted notification service, keeps it in sync, shows the service's notifications and reports what happens to them. Its brain moved here from the Flutter plugin, which is now built on it.
* Each install is an *installation* on the service, with an id and a secret made on the device and kept in one state file in `noBackupFilesDir`, which backups and device transfers leave out; a copy that still reaches another phone is noticed and never used. Everything is sent through one idempotent `PUT /sdk/v1/installations/{id}/`.
* API (`PlingBuddy`), with the names every PlingBuddy SDK uses: `initialize`, `login`, `logout`, `setRecipientData`, `setNotificationPreference`, `setTags`, `removeTags`, `setDeviceProperties`, `deleteRecipient`, `askForPermission`, `permissionStatus`, `pushToken`, `setErrorListener`, and the hooks `handleIntent` and `PlingBuddyMessaging.handleMessage`. Suspend functions have callback overloads.
* Every call returns once its change is saved on the device, except `deleteRecipient`, which answers how its first attempt ended. The SDK sends it itself, combines changes made together, retries in the call, and catches up later when the service can't be reached or rate limits it.
* Identity verification: an `identityTokenProvider` in the configuration, or a token passed to `login`.
* Errors never throw: they go to the log (tag `plingbuddy`) and the error listener, never with a credential, push token or identity token.
* `https` only, except for a local development backend; redirects are never followed.
* `Bridge`, the JSON command API framework SDKs use (`spec/bridge.md`).
