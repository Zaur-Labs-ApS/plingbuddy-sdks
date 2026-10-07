# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Flutter plugin `notification_backend`: registers a device with the notification backend, the service Zaur Labs hosts for applications (app owners don't run it themselves), and keeps its push token in sync. Dart handles all talking to the backend and the registration state. The native code asks for permission and returns the push token, the OS version and, on iOS, the APNs environment. On Android it also shows the push notifications, without Flutter (see "Android notifications" below). On iOS it ships a helper for the app's Notification Service Extension and shares the subscription with it through an App Group (see "iOS notification service extension" below). See the repo-root `CLAUDE.md` for CI, Claude Code settings and the backend repo.

## Commands

All from this directory unless noted.

```sh
flutter pub get && (cd example && flutter pub get)
flutter analyze                                   # lints: package:flutter_lints
flutter test                                      # plugin Dart tests
flutter test test/recipients_test.dart            # one file
flutter test --plain-name 'part of test name'     # one test
(cd example && flutter test)                      # example app widget test
(cd example && flutter test integration_test)     # needs a device/simulator
```

Android native tests (Robolectric, JUnit 4 via the vintage engine). Generate the Gradle config once first:

```sh
(cd example && flutter build apk --config-only --debug)
(cd example/android && ./gradlew :notification_backend:testDebugUnitTest)
(cd example/android && ./gradlew :notification_backend:testDebugUnitTest --tests '*NotificationBackendPluginTest.someTestName')
```

iOS native tests (XCTest in `example/ios/RunnerTests`, which `@testable import`s the plugin):

```sh
(cd example && flutter build ios --config-only --simulator)
(cd example/ios && xcodebuild test -workspace Runner.xcworkspace -scheme Runner \
  -destination 'platform=iOS Simulator,name=<an installed iPhone>' CODE_SIGNING_ALLOWED=NO)
# one test: add -only-testing:RunnerTests/RunnerTests/testName
# extension tests: -only-testing:RunnerTests/NotificationBackendExtensionTests
```

- The sandbox blocks the simulator service (CoreSimulator) and Flutter's cache, so `xcodebuild test`, `xcrun simctl` and `flutter` commands run outside it.
- The extension's Swift package product builds on its own, without Flutter: `(cd ios/notification_backend && xcodebuild build -scheme notification-backend-extension -destination 'generic/platform=iOS Simulator' APPLICATION_EXTENSION_API_ONLY=YES)`.
- Add files and targets to the example's Xcode project with the `xcodeproj` Ruby gem that CocoaPods ships (a throwaway script in the scratchpad), never by hand-editing `project.pbxproj`. Its `new_target` links `Foundation.framework` by a hardcoded SDK path; remove that.

Run the example against the service: a local development instance from the backend repo, or the hosted service.

```sh
cd example && flutter run \
  --dart-define=BACKEND_URL=<service URL> \
  --dart-define=APPLICATION_ID=<application id>
```

- `BACKEND_URL` defaults to `http://localhost:8000`, a local development instance; an Android emulator reaches the host at `http://10.0.2.2:8000`.
- `APPLICATION_ID` defaults to an application in a local development database.
- In user-facing docs, `baseUrl` is the hosted service's URL, provided by Zaur Labs. Don't write docs that suggest app owners run or own the backend, and don't invent its production URL; use a marked placeholder.
- The example connects without an external id. Its "Sign in" field gives the anonymous recipient the external id or moves the device to another user's recipient, and "Log out" moves it to a new anonymous one. A failed sign-in is shown as unfinished, with a "Retry sign-in" button, and a failed logout as unfinished too, rather than as either user.
- Real tokens on Android need `example/android/app/google-services.json`, kept out of git. The app's `build.gradle.kts` applies the `com.google.gms.google-services` plugin only when that file exists, so CI and clones without it still build; the plugin then gets no FCM token.
- Real tokens on iOS need a device with push entitlements. The example's Runner and NotificationService targets set no `DEVELOPMENT_TEAM`, so select your own team for both in Xcode to run on a device, and don't commit it. Automatic signing then registers the App Group `group.dk.zaur.notificationapp`. Simulator builds and the tests don't need one.
- The example's extension logs `notification_backend example: received <notification id> for subscription <subscription id>`, or `none (is the App Group set up?)` when it can't read the shared state. It shows in Console.app, not in Xcode's console, which follows only the app's process. Turn off Console's *Activities* view, which hides plain log lines.
- The Gradle wrapper pins `distributionSha256Sum`. When bumping Gradle, take the new value from `https://services.gradle.org/distributions/gradle-<version>-all.zip.sha256`.

## Architecture

**Dart flow** (`lib/`):
- Layout: the public API is `notification_backend.dart`, plus the platform interface and method channel files next to it. Everything else is in `lib/src/` and isn't public. `notification_backend.dart` re-exports the public types: `RecipientData`, `SubscriptionData`, `Languages` and `NotificationBackendException`. Its services are private fields, so tests check stored state through `storedValue(key)` instead.
- `NotificationBackend` (`notification_backend.dart`) is the public entry point. `init()` sets up the services, fetching the app version (`package_info_plus`), the OS version (native `getOperatingSystemVersion`) and, on iOS only, the APNs environment (native `getApnsEnvironment`) once per instance, and loading the `StateStore`. It then upserts the recipient and syncs the token. It can be called again, to retry after a failure or to send new data.
- `baseUrl` is required. `normalizedBaseUrl` (`src/common.dart`) gives it a trailing slash, and the services resolve relative paths (`sdk/v1/...`, no leading slash), so a path prefix like `https://example.com/push` survives.
- `init(subscriptionData:)` is the one place apps pass device properties. The facade keeps it until the next `init()` and passes it to every subscription write and to `isUpToDate`, so a change is sent on its own. The SDK sends no `provider_data`.
- On iOS, both subscription payloads carry `environment`, `sandbox` or `production`; the backend requires it for Apple and refuses it for Firebase (400 keyed `environment`), so Android sends none. `apnsEnvironmentFor` (`src/subscriptions.dart`) maps the native `aps-environment` value: `development` becomes `sandbox`, anything else, including null, `production`. It's part of the update payload and so of the fingerprint, so switching between a development build and a TestFlight/App Store build sends an update. Earlier SDK versions sent it as `provider_data.apns_environment`; their stored fingerprint no longer matches, so the first launch after upgrading sends one update with `environment`, which corrects devices the backend defaulted to `sandbox`.
- `askForPermission()` waits for `init()`'s setup (`_ready`; a `StateError` if `init()` was never called) and calls native, passing on its optional settings dialog texts. It then registers the recipient if `init()` couldn't, and upserts the subscription with whatever token came back (null means unsubscribed).
- Every backend write goes through one serial queue (`_enqueue`). A failed write doesn't block later ones. On iOS, each queued operation is followed by sharing the subscription with the extension (see "iOS notification service extension"). Queued operations must not call `_enqueue` themselves, or they deadlock. `init()` applies its `externalId`, `recipientData` and `subscriptionData` at the start of its queued recipient write, not at the call, so a write queued before it (such as an unawaited `logout()`) runs with the earlier values and can't undo them.
- The `AppLifecycleListener` is created after the first setup and re-runs the sync on resume. That's how a user enabling notifications in system Settings gets picked up. Resume errors go to `FlutterError.reportError` (library `notification_backend`); an unreachable backend is marked `silent`. `dispose()` removes the listener and closes the HTTP client the instance created.
- `init()` always sends the subscription update when a subscription id is stored. The backend's `last_seen_at` only moves on a subscription write, and the dashboard uses it to tell which devices are in use. The exception is an `init()` that just moved the device (`_finishRecipientChange` returned `switchedUser` or `finishedLogout`): the move registered the subscription already, or left no id. A claim (`claimedRecipient`) doesn't touch the subscription, so it still checks in. The resume sync and `logout()` keep the skip below, so a resume costs no request; `askForPermission()` always writes.
- Otherwise the sync sends an update unless `SubscriptionService.isUpToDate` holds. That needs both the native token and a fingerprint of the device fields (app and OS versions, `is_subscribed`, APNs environment, device properties) to match what was last sent (`lastSeenDeviceTokenSPKey`, `lastSentDeviceSPKey`). An app update is therefore sent even when the token is unchanged. With a recipient but no subscription, it registers the device as soon as the native token is non-null (Android below 13, iOS Settings, or after a recipient was registered again).
- Users: the stored recipient's `external_id` is kept in `recipientExternalIdSPKey`.
  - When `init()` gets a non-null `externalId` and the stored recipient is anonymous, `_finishUserSwitch` claims it: `RecipientService.claimRecipient` sends the external id and `RecipientData` in a recipient update and stores the external id. The device keeps its recipient and subscription, and `init()` skips its own recipient update.
  - The claim returns false, and the device is moved instead, when the backend answers 400 `does_already_exist` (the user already has a recipient, e.g. from another device) or 404. Any other error is thrown, the stored external id stays null, and the next write retries the claim. A recipient a pending logout is leaving is never claimed.
  - When the stored recipient has a different non-null external id (another user signed in), it registers that user's recipient and moves the subscription to it with `SubscriptionService.moveToRecipient`. A signed-in user's recipient is never renamed.
  - Moving registers with the current token, so the backend moves the existing subscription. Without a token, a fresh subscription is registered.
  - A null `externalId` keeps the current recipient. The facade's `_externalId` keeps the last non-null one until `logout()`, so a later `init()` without one still means that user.
  - If the move fails, the stored ids stay with the previous recipient. Every queued write (`init()`, `askForPermission()`, the resume sync) first runs `_finishRecipientChange`. With `_externalId` set, it calls `_finishUserSwitch`, which retries the claim or move when `_externalId` differs from the stored external id and throws if it fails again, so nothing is written under the previous user. The switch is done once the new recipient is stored; the move has cleared the subscription id by then, so the next write registers the device under it. The pending switch is in memory only.
  - `logout()` does the same move to a new anonymous recipient (no external id, no recipient data), so the device stays reachable and leaves the previous user. It drops an unfinished switch and moves the device away from whichever recipient is stored.
  - Before moving, `logout()` stores the recipient it leaves in `pendingLogoutRecipientSPKey`, and clears it on success. While it's set and `_externalId` is null, `_finishRecipientChange` retries the logout before every write, also after a relaunch with a plain `init()`, and throws if it fails. If another recipient is already stored, only the subscription move had failed, so the key is just cleared and the next write registers the device under that recipient; that avoids a second anonymous recipient.
  - A non-null `_externalId` (an `init()` with an external id after the logout) replaces a pending logout: moving to that user leaves the previous one too, and the same user signing in again keeps the device. The key is cleared once the switch succeeds or isn't needed; if the switch fails, it stays, so a relaunch still finishes the logout.
- `RecipientService` and `SubscriptionService` share one pattern: if an id is stored, `PUT .../<id>/update_info/`, otherwise `POST .../register/` and store the `uuid` from the response.
- Both services send through one `BackendClient` (`src/backend_client.dart`) per `NotificationBackend`. It is created in the first `init()` from the `httpClient` constructor argument, or else `http.Client()`, and closed in `dispose()` only if it created that client.
  - Each attempt times out after `requestTimeout`, and failures are retried once per `retryDelays` entry.
  - A 503 is always retried. A network error, a timeout, a 502 or a 504 is retried only for idempotent requests, because the backend may have handled the request anyway.
  - Idempotent means updates, recipient register with an `external_id`, and subscription register with a token. An anonymous recipient register or a token-less subscription register would create duplicates.
- Every request goes through `checkedResponse` (`src/common.dart`): only 200/201/204 count as success. Anything else, a network error or a timeout throws `NotificationBackendException` (`src/notification_backend_exception.dart`). It carries `statusCode` (null if unreachable or timed out) and the decoded JSON error body as `errors`, so callers can branch on `isNotFound`, `hasErrorFor('recipient_id')` or `errorCode`. `uuidFromResponse` accepts 200 or 201 and throws when there's no string `uuid`. Ids and the last-sent token are stored only after a successful answer. Errors propagate out of `init()`, `askForPermission()` and `logout()`.
- Recovery from stale ids lives in the services, and each case retries at most once:
  - A 404 on recipient update calls `RecipientService.reregisterRecipient`. It clears all stored ids, because the backend cascades subscriptions with recipients, and registers again. The sync in `init()` then registers the subscription again if the device has a token.
  - In `SubscriptionService.createUpdateSubscription`, a 404 on update, or a 400 keyed `provider_token` (another subscription has the token), falls back to `POST register/`. The backend moves the token's subscription to this recipient, and its uuid is adopted.
  - A 400 keyed `recipient_id` on register calls the `reregisterRecipient` callback the facade passes in, then registers once more.
  - A 400 keyed `application_id` (`isInvalidApplication`) is a configuration error and is never retried.
- Subscription register and update payloads are built separately (`getRegisterPayload`/`getUpdatePayload`): the update payload has no `recipient_id` or `provider`, because the backend ignores them on update.
- `currentPlatformNames()` (`src/common.dart`) sets `provider` and `operating_system` from `defaultTargetPlatform`: `apple`/`ios` on iOS (raw APNs token, hex-encoded, no Firebase), `firebase`/`android` on Android (FCM token). On the web and any other platform it throws `UnsupportedError`, and `init()` calls it first so it fails before any native or backend call. `app_version`, `operating_system` and `operating_system_version` are cut to 255 characters, the backend's `max_length`. Send the short native OS version, not `Platform.operatingSystemVersion`: on Android that's a ~100-character kernel string rather than a version.
- `RecipientData` upper-cases `countryCode` and asserts it has two letters, since the backend only accepts upper-case ISO 3166-1 alpha-2 codes.
- `StateStore` (`src/state_store.dart`) wraps `SharedPreferencesAsync` with an in-memory cache (`getValue`/`setValue`). Setting a value to null removes the key. `load(scope:)` stores `storeScope(...)` (`applicationId@host:port`, plus the path prefix if there is one) and clears the ids when the stored scope differs, so switching application or backend starts over instead of sending foreign uuids. Ids without a stored scope are adopted. `clear()` and the scope reset cover every key in `_idKeys`, so add new per-recipient keys there. `pendingLogoutRecipientSPKey` is one: it only means something for the stored recipient, so it goes with the ids when they're cleared (scope reset, or the recipient registered again).

**Platform channel** `notification_backend` has five methods, implemented in `android/.../NotificationBackendPlugin.kt` and `ios/notification_backend/Sources/notification_backend/NotificationBackendPlugin.swift`:
- `askForPermission`: prompts if the OS still allows it. If permission was permanently denied, it shows a dialog offering to open Settings and returns null. It takes optional `settingsTitle`/`settingsMessage`/`settingsOpenButton`/`settingsCancelButton`. The default texts are duplicated in Kotlin and Swift, so keep them in sync.
- `getToken`: returns the token only if notifications are already enabled, never prompts.
- `getOperatingSystemVersion`: returns the short OS version, `Build.VERSION.RELEASE` on Android (e.g. `14`) and `UIDevice.current.systemVersion` on iOS (e.g. `17.5`).
- `getApnsEnvironment` (iOS only; Android answers not-implemented and Dart never calls it there) returns `development` or `production`.
  - It's read from the `aps-environment` entitlement in the app's `embedded.mobileprovision`: the plist between `<?xml`/`<plist` and `</plist>`, parsed with `PropertyListSerialization`.
  - Simulator builds always report `development`. No profile (App Store, TestFlight) reports `production`, as does an unreadable profile or one without the entitlement; those last two cases are logged.
  - Parsing is `NotificationBackendPlugin.apnsEnvironment(fromProvisioningProfile:)`, and the profile lookup is injected, so tests use fixture data.
- `shareState` (iOS only, like `getApnsEnvironment`) takes `applicationId`, `baseUrl` and `subscriptionId` and writes them to the App Group for the Notification Service Extension, or removes them when `subscriptionId` is null (`NSNull`). It does nothing without an App Group, logs and changes nothing when the ids are missing, and always answers `nil`. See "iOS notification service extension".
- Both sides give up on a token after 15 s and return null, because FCM/APNs hang without answering when offline. Both coalesce concurrent token requests into one FCM/APNs request, whose answer resolves them all. On Android a token arriving after the timeout is dropped (`activeTokenFetch`), so it can't answer a newer request.
- Android fetches tokens through `TokenSource` (`FirebaseTokenSource` in production). The plugin's public no-argument constructor is what Flutter uses; tests pass a fake to the internal one.
- Android tells "never asked" from "permanently denied" on API 33+ with a marker file in `noBackupFilesDir`, because Auto Backup would restore a SharedPreferences flag after a reinstall. It's written only when `onRequestPermissionsResult` has non-empty results; empty results mean the request was cancelled.
- A config-change detach (rotation) keeps pending permission requests waiting for the answer in the recreated activity. Only the final `onDetachedFromActivity` resolves them with null. `onDetachedFromEngine` cancels pending timeouts and drops every pending token, permission and Settings dialog caller without answering, since the channel is gone; it clears `settingsDialog` before dismissing it, so the dismiss listener answers no one.
- The Android Settings dialog is shared: concurrent calls wait for the one showing, and all of them resolve when it's dismissed.
  - Both detach paths close it and resolve its callers with null, because its window belongs to the old activity. Dart can ask again after a rotation.
  - It uses `Theme.DeviceDefault(.Light).Dialog.Alert`, chosen by the system's dark mode (`settingsDialogTheme`), not the host activity's launch theme.
  - "Open Settings" falls back from the app's notification settings to its app details screen, and logs if neither exists.
- Android only requests `POST_NOTIFICATIONS` when both the device and the host app's `targetSdkVersion` are 13+ (`hasRuntimePermission`). An app targeting 12L or lower gets the Settings dialog instead, because Android ignores its request and prompts by itself when it creates a notification channel.
- A platform limitation to know about: on Android 11+, dismissing the system prompt (back, or a tap outside it) counts as a denial, and after two Android stops prompting. That user then gets the Settings dialog as if they had denied for good.
- The plugin manifest declares `INTERNET` (the SDK talks to the backend), `POST_NOTIFICATIONS` and `NotificationBackendMessagingService`. The plugin's Gradle settings file is `android/settings.gradle.kts`; the build only works inside a host app, such as the example.
- If Firebase isn't initialized (no `google-services.json`), Android logs and returns null instead of crashing.
- `askForPermission` creates the notification channel once notifications are enabled (already, or just granted), so users see it in Settings before the first push. Never before: for an app targeting 12L or lower, creating the first channel makes Android show its own prompt on top of the Settings dialog.
- iOS registers the plugin as an application delegate to receive `didRegisterForRemoteNotificationsWithDeviceToken`.
- The iOS plugin is `@MainActor`. Flutter and UIKit call in on the main thread, so the `nonisolated` entry points (`register(with:)`, `handle`, the application delegate callbacks) wrap their bodies in `MainActor.assumeIsolated`. The podspec's `swift_version` is 5.9.
- The iOS plugin's dependencies are injected through an internal initializer whose defaults are the real ones: the notification center (behind `NotificationAuthorizing`), the `registerForRemoteNotifications` call, the token timeout, the alert presenter, the provisioning profile lookup and the `SharedStateStore` (`SharedStateStore.forAppGroup()`, resolved when the plugin is created).
- iOS builds with both CocoaPods and Swift Package Manager from the same files in `ios/notification_backend/Sources/`: the plugin in `notification_backend/`, the extension helper in `notification_backend_extension/`.
  - `ios/notification_backend/Package.swift` is the Swift package. Its libraries are `notification-backend` (hyphenated, which is how Flutter refers to plugin products) and `notification-backend-extension`. Neither has a Flutter dependency; Flutter's generated packages provide `Flutter`, as in Flutter's plugin template. The plugin target depends on the extension target, since it writes the state the extension reads.
  - `ios/notification_backend.podspec` points `source_files` at both directories and `resource_bundles` at the plugin's manifest. Flutter only installs this pod, so the extension's sources are compiled into it rather than being a pod dependency, which every app would have to add to its Podfile. Move or add files in both the podspec and `Package.swift`.
  - `ios/notification_backend_extension.podspec` builds only `notification_backend_extension/`, with `APPLICATION_EXTENSION_API_ONLY`, and its own manifest bundle. Apps add it to their extension target in the Podfile.
  - So the extension's types live in the plugin's module under CocoaPods and in their own module under SPM. The plugin imports them behind `#if canImport(notification_backend_extension)`, and they're `public` because SPM needs that across modules (`package` access needs a `-package-name` that CocoaPods doesn't pass).
  - The example builds with CocoaPods. To try SPM without changing global Flutter config, prefix commands with `FLUTTER_SWIFT_PACKAGE_MANAGER=true` (it doesn't override an explicitly set `flutter config` value), or use a throwaway copy of the example with `flutter: config: enable-swift-package-manager: true` in its pubspec. Don't commit the Xcode project changes that migration makes.
  - In such a copy, drop the Podfile's `NotificationService` block and give the extension target an `XCSwiftPackageProductDependency` with `productName = notification-backend-extension` and no package. Xcode resolves it by name through Flutter's generated package. That's how the SPM setup was verified: it builds, and the extension links the helper statically, without Flutter. Xcode's *+* dialog in *Frameworks and Libraries* wasn't checked.
- Both builds ship `PrivacyInfo.xcprivacy`: CocoaPods as the `notification_backend_privacy` resource bundle, SPM as a processed resource.
  - It declares only what the SDK collects by itself once `init()` runs: the push token (`DeviceID`), and app version, OS name and version, subscription state and APNs environment (`OtherDataTypes`). Both are linked to the recipient, not used for tracking, and for app functionality.
  - Whoever makes the SDK send another field automatically must add it to the manifest.
  - Data the app passes in (`externalId`, `RecipientData`, `SubscriptionData`) is the app owner's to declare.
  - The plugin doesn't track. Its one required-reason API is `UserDefaults` in the App Group (`NSPrivacyAccessedAPICategoryUserDefaults`, reason `1C8F.1`); update the manifest if that changes.
  - The extension module ships its own `PrivacyInfo.xcprivacy` (bundle `notification_backend_extension_privacy` under CocoaPods): the same `UserDefaults` entry and no collected data, since it sends nothing yet. Event reporting (#7) must add what it sends.
- iOS asks again for `.provisional` in `askForPermission`, to upgrade quiet delivery to full authorization. `getToken` treats `.provisional` as authorized. `requestAuthorization` errors are logged and count as not granted.
- Concurrent iOS token requests share one `registerForRemoteNotifications` call; each request keeps its own timeout.
- The iOS Settings alert is shared: concurrent calls wait for the one showing.
  - If there's no presenter, or the presenter isn't in a window or is being dismissed, or presenting fails, the callers are resumed right away, so Dart can't hang.
  - `topViewController()` prefers the `.foregroundActive` scene and its key window, falls back to the first scene and window, and logs when there's none.

**iOS notification service extension** (`ios/notification_backend/Sources/notification_backend_extension/`). APNs pushes carry `"mutable-content": 1` and a top-level `notification_id` (payload in the repo-root `CLAUDE.md`), so iOS runs the app's Notification Service Extension, if it has one, before showing them. It's groundwork for reporting `received` (#7). Alerts show without an extension. A plugin can't add the target, so app owners do (README); the SDK ships what it links:
- `NotificationBackendExtension` is the helper the owner's `UNNotificationServiceExtension` forwards both methods to.
  - `notificationId(from:)` reads the top-level `notification_id`. A blank or non-string value counts as missing, as in Android's `PushMessage`.
  - `didReceive` returns false, without calling the content handler, for a push without one, which is another sender's and left to the owner. It isn't `@discardableResult`, so ignoring that is a compiler warning. For the service's pushes it delivers `request.content` unchanged and returns true.
  - `serviceExtensionTimeWillExpire` delivers whatever is still pending. The pending delivery is taken under an `NSLock`, read and cleared in one step, and run after unlocking, so the content handler runs exactly once even when iOS calls the timeout on another thread. With pass-through there's rarely anything pending; #7's asynchronous reporting relies on it.
- `SharedStateStore` keeps `SharedState` (application id, normalized base URL, subscription id) in the App Group's `UserDefaults` as **one dictionary under one key** (`notification_backend_shared_state`). A single key is written atomically, so the extension never reads a mix of an old and a new state. `write(nil)` removes it, and `read()` returns nil for missing or incomplete state.
- The App Group id is the `NotificationBackendAppGroup` key in each target's Info.plist; in an extension, `Bundle.main` is the extension's bundle. `SharedStateStore.forAppGroup()`:
  - No key or a blank one: nil, quietly, because the app has no extension.
  - Key set but `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` nil (the entitlement or profile lacks the group): nil, logged once per process (`loggedUnavailableContainer`, under a lock). `UserDefaults(suiteName:)` alone can't tell, because without the entitlement it succeeds with a store only that process sees.
- Dart keeps the state current from `_enqueue`: `whenComplete(_shareStateIfChanged)` runs after every queued operation, also a failed one, before the next one starts.
  - Every change of the subscription id happens in a queued operation (setup and scope reset, register, user switch, logout, the stale-id recoveries), so this is the one place that shares it. A failed move can clear the id before its register fails; the extension then sees no subscription rather than the previous user's.
  - Because `_queue` chains on the result including the share, states reach the extension in the order the ids changed, and only one read-compare-share runs at a time. Unawaited shares could arrive out of order and leave the extension on an older state that Dart believes is current.
  - It compares `(applicationId, baseUrl, subscriptionId)` with `_lastSharedState`, kept in memory and set only after a successful call. A new instance (a launch) shares once even when nothing changed, which catches up an extension added by an app update; a failed share is retried after the next operation.
  - `_sharedStateScope` is set in `_setUp` on iOS only, so Android and a failed first setup share nothing. Errors go to `FlutterError.reportError` and never fail the write.
- The example app's `NotificationService` target (`example/ios/NotificationService/`):
  - Bundle id `dk.zaur.notificationapp.NotificationService`, and App Group `group.dk.zaur.notificationapp` in both entitlements files and both Info.plists.
  - Its per-configuration xcconfigs include the Pods xcconfig and `Flutter/Generated.xcconfig`. That gives it `FLUTTER_BUILD_NAME`/`FLUTTER_BUILD_NUMBER`, because iOS requires an extension's version to match the app's. CocoaPods keeps a custom base configuration that includes its own.
  - The Podfile's `NotificationService` block sits outside `Runner`, so the extension gets only `notification_backend_extension` and never Flutter. CocoaPods embeds that framework through Runner's `[CP] Embed Pods Frameworks`, so the extension target has no embed phase of its own, and its runpath includes `@executable_path/../../Frameworks`.
  - Runner's *Embed Foundation Extensions* phase sits before *Thin Binary*; after it, Xcode reports a dependency cycle.

**Android notifications** (`android/src/main/kotlin/dk/zaur/notification_backend/`). The backend sends FCM data-only messages (payload in the repo-root `CLAUDE.md`), which Android doesn't show by itself, so the plugin does, with no Flutter engine and nothing from Dart:
- `NotificationBackendMessagingService` (declared in the plugin manifest) calls the public `NotificationBackendMessaging.handleMessage(context, message)`, which apps with their own messaging service call instead (README: `firebase_messaging`). It returns false for a message without a `notification_id` (another sender's, left to the app) or with no title or body. `onNewToken` isn't overridden; Dart's resume sync picks up a new token.
  - Android delivers to one service. `firebase-messaging` declares an empty fallback service at priority -500, which ours (0) beats; `firebase_messaging`'s Flutter plugin declares one at 0, a tie decided by manifest merge order. That plugin gets messages through its own broadcast receiver, so its service only matters for `onTokenRefresh`.
- `PushMessage.from` reads `data` (`notification_id`, `title`, `body`, `image`) and returns null without a `notification_id`: only the backend's messages are shown, so an app that shows its own FCM messages doesn't get them twice. A `notification` block is never read. Blank values count as missing.
- `NotificationDisplayer.show` returns a `DisplayOutcome` (`Displayed`, `Duplicate`, `Ignored`, `Suppressed(PERMISSION_DENIED | CHANNEL_DISABLED)`, `Failed`), the seam for reporting events later. In order:
  - No title or body: `Ignored`, and the id isn't recorded.
  - An id `SeenNotificationIds` has: `Duplicate`.
  - `areNotificationsEnabled()` false (also without `POST_NOTIFICATIONS` on 13+): `Suppressed`. This is checked before the channel is created, because for an app targeting 12L or lower, creating the first channel makes Android prompt for permission.
  - It ensures the channel, then checks its importance: `NONE` is `Suppressed`.
  - Both suppressions record the id, so a copy arriving after the user turns notifications back on still counts as the same notification.
  - Only then does it load the picture, so a skipped notification downloads nothing, and posts with `notify(tag = notification id, 0, ...)`. A `RuntimeException` from `notify()` is logged and gives `Failed` instead of crashing the app's background process.
  - A posted id is recorded only after `notify()`, so if the process is killed while the picture loads, or posting fails, a copy can still be shown. Check (`contains`) and record (`add`) are separate calls; FCM runs `onMessageReceived` one message at a time, so only an app calling the helper from several threads at once could post one id twice, and the tag then replaces the first copy silently.
- The tap `PendingIntent` opens the launch activity with `EXTRA_NOTIFICATION_ID` and `CLEAR_TOP | SINGLE_TOP` (like FCM's own notifications, so a running app gets `onNewIntent`). Android reuses a `PendingIntent` whose request code and intent match, ignoring extras, so a shared one would hand an older notification the newest one's id. Each intent gets the notification id as its identifier (Android 10+) and its hash as the request code; below Android 10 two ids with the same hash still share one. Never a data URI: Flutter reads that as a deep link.
- `SeenNotificationIds` keeps the last 100 ids as a JSON array in its own SharedPreferences file. `add()` is a read-modify-write under one process-wide lock, since instances share the file, and writes with `commit()`, because the process is often killed right after a push. Auto Backup restoring it is harmless: ids are unique.
- `HttpsImageLoader` takes https URLs only and runs the download on its own daemon thread, abandoned after 5 s in total, like FCM's own image download (connection timeouts are per step and don't cover DNS). Being interrupted (the service stopping) also gives up, keeping the interrupt flag. It refuses more than 5 MB, by `Content-Length` or while reading, and `decodeScaled` subsamples while decoding, then scales the longest side to 1024 px (`scaledToFit`). Any failure means a text-only notification. `show()` therefore blocks; never call it on the main thread.
- The large icon is a separate thumbnail scaled to `notification_large_icon_width`, so the notification doesn't carry the full picture twice. Android 9+ shrinks it further itself (`reduceImageSizes`), which matters to the tests.
- The channel is `notification_backend_default`, `IMPORTANCE_HIGH`, created through `NotificationChannelCompat` (a no-op below Android 8). Its name, the small icon and the accent colour are resources apps override by name: `notification_backend_channel_name` (translated in `values-da`/`-sv`/`-nb`/`-fi`/`-de`), `drawable/notification_backend_ic_notification`, and `notification_backend_color`, transparent for none.

## Testing patterns

- Dart tests never hit the network. `test/helpers/fake_backend.dart` provides `FakeBackend`, which records requests and answers like the backend does: `register/` with configurable UUIDs and `registerStatus` (201, or 200 for existing records), and `update_info/` with an empty 204. Like the backend, it answers a subscription register with 400 keyed `environment` unless an Apple one carries `sandbox` or `production` and any other carries none. `answer(method, pathSuffix, ..., times:)` overrides matching requests (all of them, or the next `times`) with `FakeBackend.json(status, body)`, `FakeBackend.html(status)` or `FakeBackend.networkError`. `FakeBackend.noAnswer` never answers, to test timeouts. It injects itself through `http.runWithClient`, and `NotificationBackend` creates its `http.Client` in the first `init()`, so that must run inside `backend.run(...)`. Alternatively pass `httpClient: backend.client`. Service tests use `backend.backendClient()`. Construct test instances with `retryDelays: instantRetryDelays`, so retries don't wait for real.
- `flutter_test` reports Android as `defaultTargetPlatform`, so payloads say `firebase`/`android`. Set `debugDefaultTargetPlatformOverride` (and reset it in a tear-down) to test iOS or unsupported platforms.
- Also in the helpers: `useInMemoryPreferences(...)` seeds stored ids, and `FakeNotificationBackendPlatform` replaces `NotificationBackendPlatform.instance`, and `storedValue(key)` reads what the SDK persisted. Tests also call `PackageInfo.setMockInitialValues`.
- `FakeNotificationBackendPlatform.sharedStates` records every `shareState` call in order, and `shareStateError` makes it throw. Sharing only happens on iOS, so those tests set `debugDefaultTargetPlatformOverride`. Each `init()` is two queued operations (setup, then the recipient write), so a failing share is reported twice per `init()`. The example's widget test has its own fake platform, which needs every new platform method too.
- Kotlin tests run under Robolectric at `sdk = [33]`, with a `FakeTokenSource` that answers right away or holds callbacks for `answer(index, token)`. Use `shadowOf(Looper.getMainLooper()).idleFor(...)` to run the 15 s timeout. Firebase is never initialized there, which the one test using the default constructor relies on.
  - `setUp` sets the test app's `targetSdkVersion` to 33, because the library's test manifest declares none, and without it no permission is ever requested.
  - `shadowOf(application).checkActivities(true)` makes unresolvable intents throw, which is how the Settings fallback is tested.
  - The notification tests (`NotificationDisplayerTest`, `NotificationBackendMessagingTest`) check Robolectric's `NotificationManager` (`activeNotifications`, tags, extras, `shadowOf(contentIntent).savedIntent`). The test app has no activities, so `registerLaunchActivity()` adds a launcher one. `FakeImageLoader` replaces the download.
  - Build FCM messages with `RemoteMessage.Builder(...).setData(...)`. A message with a `notification` block is a `RemoteMessage(Bundle)` with `gcm.n.*` keys plus `gcm.n.e=1`, the marker without which FCM ignores the block.
  - `"Aa"` and `"BB"` have the same `hashCode()`, which tests the `PendingIntent` identifier. `FakeImageLoader.onLoad` runs while the picture "loads", to check what's recorded by then. The large icon's bitmap is read through the hidden `Icon.getBitmap()`, which Robolectric's android-all jar has.
  - The library manifest is merged into the test app's, so `resolveService` checks the messaging service's declaration.
  - `NotificationImageLoaderTest` uses `@GraphicsMode(NATIVE)` to decode real PNGs. It passes `HttpsImageLoader` a `download` function instead of the network; the real download (`downloadImage`) is only exercised on a device.
  - Mockito runs as a `-javaagent` (the `mockitoAgent` configuration in `build.gradle.kts`), so there's no self-attach warning on JDK 21.
- iOS tests (`RunnerTests`, a `@MainActor` XCTestCase) build the plugin with a `FakeNotificationCenter`, a registration closure that answers right away or never, a short timeout and a presenter.
  - They cover the authorization branches, token coalescing, timeouts and no double resume, Settings alert coalescing and the cases where the alert can't be shown, the APNs environment from fixture provisioning profiles, plus `SettingsPrompt` parsing and token encoding.
  - `FakeRegistrar` checks that `register(with:)` adds the method call and application delegates.
  - `completeSettingsPrompts()` stands in for tapping an alert button, since `UIAlertAction` handlers can't be triggered from tests.
  - `shareState` tests build the plugin with a `SharedStateStore` on a throwaway `UserDefaults` suite and read it back through a second store on the same suite.
  - Real prompts and APNs are left to the integration test.
- `NotificationBackendExtensionTests` (`example/ios/RunnerTests/`) covers the extension module. CocoaPods compiles it into the plugin, so it's reached through `@testable import notification_backend`, and RunnerTests needs no extra pod.
  - Real App Groups need signed builds, so the store runs on a throwaway suite (`UserDefaults(suiteName: "notification_backend_tests.<uuid>")`, removed in `tearDown`).
  - `forAppGroup(_:containerURL:log:)` takes the Info.plist value, the container lookup and the logger, for the quiet/broken/working cases. `setUp` resets `SharedStateStore.loggedUnavailableContainer`, a static.
  - The helper's tests build `UNNotificationRequest`s from `UNMutableNotificationContent` and count content handler calls.
  - The extension running on a device, with the App Group, is checked by hand with the example's Console.app log line.

## Accepted trade-offs

Deliberate choices that reviews shouldn't raise again.

- Android ensures the notification channel on every push, an extra call to the system per message. It's also what renames the channel after the user changes language or the app changes its name string.
- Each Kotlin file that logs declares its own private `TAG = "notification_backend"` instead of sharing one constant.
