## 1.1.0

Released 2026-12-06.

* The podspecs moved to the repository root, so CocoaPods apps can add both pods with `:git` and the release's tag (trunk takes no new pods). `PlingBuddySDK` depends on `PlingBuddyExtension` at its own version.
* The app coming to the foreground is reported as `app_launched` the first time in the process, also after a launch in the background, and as `app_resumed` after that, instead of `app_opened`.

## 1.0.0

Released 2026-11-11.

* The PlingBuddy iOS SDK: registers the device with PlingBuddy, the hosted notification service, keeps it in sync and reports what happens to the service's notifications. Its brain moved here from the Flutter plugin, which is now built on it. Two modules: `PlingBuddySDK` for the app and `PlingBuddyExtension` for its Notification Service Extension, as a Swift package (manifest at the repository root) and as CocoaPods pods.
* Each install is an *installation* on the service, with an id and a secret made on the device and kept in one state file, in the App Group (or else Application Support), excluded from backup and readable after the first unlock. A copy on another phone, from a device-to-device transfer, is noticed and never used. Everything is sent through one idempotent `PUT /sdk/v1/installations/{id}/`.
* API (`PlingBuddy`), with the names every PlingBuddy SDK uses: `initialize`, `login`, `logout`, `setRecipientData`, `setNotificationPreference`, `setTags`, `removeTags`, `setDeviceProperties`, `deleteRecipient`, `askForPermission`, `permissionStatus`, `pushToken`, `setErrorListener`, and the hooks for the app delegate's APNs callbacks, an app's own notification delegate (`handleWillPresent`, `handleDidReceive`) and framework wrappers (`installNotificationDelegate(leavingAlone:)`).
* Every call returns once its change is saved on the device, except `deleteRecipient`, which answers how its first attempt ended. The SDK sends it itself, combines changes made together, retries in the call, and catches up later when the service can't be reached or rate limits it.
* Identity verification: an `identityTokenProvider` in the configuration, or a token passed to `login`.
* `PlingBuddyNotificationService` reports `received` from the app's Notification Service Extension.
* Errors never throw: they go to `os_log` and the error listener, never with a credential, push token or identity token.
* `https` only, except for a local development backend; redirects are never followed.
* Privacy manifests for both modules, with the installation id as *Device ID*; no required-reason API.
* `Bridge`, the JSON command API framework SDKs use (`spec/bridge.md`).
