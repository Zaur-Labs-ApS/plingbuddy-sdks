---
paths:
  - "flutter/**"
  - "docs/flutter/**"
---

# The Flutter SDK (`flutter/`)

Guidance for Claude Code when working on the Flutter plugin in `flutter/`. Commands run from `flutter/`, and paths are relative to it, except those that start with a top-level folder of the repository (`spec/`, `docs/`, `android/`, `ios/`, `flutter/`) and the relative paths inside quoted build settings.

The PlingBuddy Flutter SDK, plugin `plingbuddy`: a translation layer over the native SDKs in `android/` and `ios/`, which hold the brain (state, sync, events, notifications). Dart holds no state, does no HTTP and runs no timers; each call becomes a command of the native `Bridge` (`spec/bridge.md`). What the SDK does is specified in `spec/` and described in `.claude/rules/android.md` and `.claude/rules/ios.md`; the design is `docs/internal/design/native-brain.md`. The user-facing docs are `docs/flutter/` (the README only points to them). See the repo-root `CLAUDE.md` for CI, Claude Code settings and the backend repo.

## Commands

All from `flutter/` unless noted.

```sh
flutter pub get && (cd example && flutter pub get)
flutter analyze                                   # lints: package:flutter_lints
flutter test                                      # the translation tests
(cd example && flutter test)                      # example app widget test
(cd example && flutter test integration_test)     # needs a device/simulator
```

Android plugin tests (Robolectric, JUnit 4 via the vintage engine), with the SDK built from `android/` through the example's composite build:

```sh
(cd example && flutter build apk --config-only --debug)
(cd example/android && ./gradlew :plingbuddy:testDebugUnitTest)
```

- Gradle needs JDK 17 or 21 (CI uses 17); it fails on JDK 25 with only the version number as its error. Point `JAVA_HOME` at one, e.g. Android Studio's `/Applications/Android Studio.app/Contents/jbr/Contents/Home`.
- The included SDK build needs `ANDROID_HOME` or a gitignored `android/local.properties`.

iOS plugin tests (XCTest in `example/ios/RunnerTests`, which `@testable import`s the plugin):

```sh
(cd example && flutter build ios --config-only --simulator)
xcrun simctl boot <simulator id>
(cd example/ios && xcodebuild test -workspace Runner.xcworkspace -scheme Runner \
  -destination 'id=<simulator id>' -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO)
```

- Boot the simulator first, and leave parallel testing off. Otherwise `xcodebuild` tests on a fresh clone of it, which here once hung for ten minutes without booting and otherwise adds about a minute. Pick an iPhone on a recent runtime; `xcrun simctl list devices available` lists them, oldest runtime first.
- The test host is the example app, which calls `initialize` at launch, so these tests mustn't depend on whether the SDK is initialized.
- The sandbox blocks the simulator service (CoreSimulator) and Flutter's cache, so `xcodebuild test`, `xcrun simctl` and `flutter` commands run outside it.
- `flutter build ios --config-only` runs `pod install`, which picks up new Swift files in the SDK pods too. It also rewrites `Runner.xcodeproj/project.pbxproj` (empty `inputPaths`/`outputPaths`); revert that rather than committing it.
- Add files and targets to the example's Xcode project with the `xcodeproj` Ruby gem that CocoaPods ships (a throwaway script in the scratchpad), never by hand-editing `project.pbxproj`. Its `new_target` links `Foundation.framework` by a hardcoded SDK path; remove that.

Run the example against the service: a local development instance from the backend repo, or the hosted service (`https://staging.plingbuddy.com/` or `https://app.plingbuddy.com/`).

```sh
cd example && flutter run \
  --dart-define=BACKEND_URL=<service URL> \
  --dart-define=APPLICATION_ID=<application id>
```

- `BACKEND_URL` defaults to `http://localhost:8000`, a local development instance. The SDK allows `http` only for local and private addresses: an Android emulator reaches the host at `http://10.0.2.2:8000`, an Android device at the computer's LAN address, or either at `http://localhost:8000` after `adb reverse tcp:8000 tcp:8000`. The backend answers a host its `ALLOWED_HOSTS` doesn't have, such as `10.0.2.2`, with a `400` (`DisallowedHost`), which the SDK reports as `request_refused`; `adb reverse` avoids it.
- `flutter build ios --simulator` can fail with "does not contain architectures arm64 x86_64" when it builds universal. Write the `--dart-define`s with `flutter build ios --config-only --simulator --dart-define=...` instead, then build with `xcodebuild -workspace Runner.xcworkspace -scheme Runner -destination 'id=<simulator id>' CODE_SIGNING_ALLOWED=NO` and install the app with `xcrun simctl install`. The example's debug build allows cleartext to any host (`example/android/app/src/debug/res/xml/network_security_config.xml`); a release build refuses it.
- To see the installation and its events, open the backend's Django admin after a test send.
- `APPLICATION_ID` defaults to an application in a local development database.
- The example starts the SDK without an external id. "Sign in" calls `login`, "Log out" `logout`, and "Delete recipient" `deleteRecipient`, showing how it ended. Since the plugin never throws, the screen shows what was asked for; failures are in the debug console.
- Real tokens on Android need `example/android/app/google-services.json`, kept out of git. The app's `build.gradle.kts` applies the `com.google.gms.google-services` plugin only when that file exists, so CI and clones without it still build; the SDK then gets no FCM token.
- Real tokens on iOS need a device with push entitlements. The example's Runner and NotificationService targets set no `DEVELOPMENT_TEAM`, so select your own team for both in Xcode to run on a device, and don't commit it. Automatic signing then registers the App Group `group.dk.zaur.notificationapp`. Simulator builds and the tests don't need one.
- The example's extension logs `plingbuddy example: received <notification id>, installation found`, or `no installation found (is the App Group set up?)`. It never logs the installation id or secret. It shows in Console.app, not in Xcode's console, which follows only the app's process. Turn off Console's *Activities* view, which hides plain log lines.
- The Gradle wrapper pins `distributionSha256Sum`. When bumping Gradle, take the new value from `https://services.gradle.org/distributions/gradle-<version>-all.zip.sha256`.

## Wiring to the native SDKs

Apps get the Android SDK from Maven Central and the iOS SDK through the plugin's `Package.swift` (by URL) or, with CocoaPods, two `:git` pods in their Podfile, since trunk takes no new pods. The example wires in this repository's SDKs instead, so a branch is tested with its own SDKs:
- **Android:** the plugin depends on `com.plingbuddy:plingbuddy-android` (`api`, so apps can call `PlingBuddyMessaging.handleMessage`). `example/android/settings.gradle.kts` does `includeBuild("../../../android")` when that build exists, which substitutes it by group and project name; a copy of the example from pub.dev, without the repository, gets it from Maven Central. The SDK's manifest brings the permissions, the messaging service, the permission activity and the dismiss receiver; the plugin's manifest is empty.
- **iOS:** the plugin's podspec depends on `PlingBuddySDK`, at the plugin's version, and the example's Podfile adds `PlingBuddySDK` and `PlingBuddyExtension` with `:path` to the repository root (where the podspecs are) when the podspecs are there, and otherwise with `:git` and the release's tag, which `check_release.py` checks, the extension pod also in the `NotificationService` block, outside `Runner`, so the extension never links Flutter.
- **SPM:** `ios/plingbuddy/Package.swift` depends on the root package by URL, `exact:` the plugin's version (bump it with the release), with the product's package named by the URL's identity, `plingbuddy-sdks`. The example and CI stay on CocoaPods (Flutter 3.41 has SPM off by default), since a local package's identity is its folder name, which differs per worktree, and a URL would build the published SDK, not the branch's. To build the SPM path, copy the repository to a folder named `plingbuddy-sdks`, point the copy's `Package.swift` at it with an absolute `.package(path:)` (Flutter reaches plugins through symlinks), set `flutter: config: enable-swift-package-manager: true` in the copy's example pubspec, drop the `Runner` SDK pods, run `flutter build ios --config-only --simulator` in the copy's example (it adds the Swift Package Manager integration to the Xcode project, and says so), then build with `xcodebuild`.
- The SDK pods ship the privacy manifests; the plugin collects nothing itself and has none.
- **pub.dev:** the package is this folder. `repository` names the folder's URL (`.../tree/main/flutter`), which pub.dev resolves the README's relative links against. The bundled example falls back to the published SDKs, so it builds from the pub cache too. Check with `flutter pub publish --dry-run`.

## Architecture

- **Dart** (`lib/plingbuddy.dart`, types in `lib/src/types.dart`): `PlingBuddy` sends each call over the method channel `plingbuddy` as the bridge command of the same name, with the arguments as a JSON object (null ones left out) and the result as JSON text. It listens on the event channel `plingbuddy/events` from the first call; each event is `[name, payloadJson]`.
  - `error` events become a `PlingBuddyError` reported to `FlutterError.reportError` (library `plingbuddy`), `silent` when `transient`. A `PlatformException` from a refused command (`not_implemented`, `malformed_arguments`) is reported too, and the call answers its default. Nothing throws.
  - `identityTokenRequested` calls the latest `initialize`'s `identityTokenProvider` and answers with `provideIdentityToken`; a provider that throws is reported as `identity_setup_error` naming only the error's type, since its message can hold the app's credentials, and answers `failed: true`, which the SDK treats as a transient failure (asked again later), not as no token. The SDK waits 10 s.
  - The channel state is static: the SDK is one per process. `dispose()` cancels the event subscription; the bridge buffers events until the next call listens again.
  - On web and desktop every call reports `unsupported_platform` and answers its default, without touching the channel.
- **One listener, many engines.** The bridge has one event listener per process, but each Flutter engine (a background isolate's from workmanager and the like too) has its own plugin instance. Both plugins keep the listening instances in a static list, oldest first, and give the listener to the oldest: a later engine can't take the identity token requests away from the UI isolate, whose `initialize` set the provider. When it cancels or its engine detaches (Android `onDetachedFromEngine`, iOS `detachFromEngine(for:)`), the next one takes over; with none, the bridge buffers. Flutter calls plugins on the main thread only, so the list needs no lock.
- **Android** (`flutter/android/.../PlingBuddyPlugin.kt`): the method channel runs `Bridge.shared(context).handle`, the event channel listens as above, and taps go to `PlingBuddy.handleIntent` from `onAttachedToActivity` (a tap that started the app) and `onNewIntent` (returning false, so others still get it). A config-change reattach hands over the same intent, whose extra the SDK removed already.
- **iOS** (`flutter/ios/plingbuddy/Sources/plingbuddy/PlingBuddyPlugin.swift`, `@MainActor`, with `nonisolated` entry points wrapped in `MainActor.assumeIsolated`): the channels go to `Bridge.shared`, and the plugin registers as an application delegate to forward the APNs callbacks to `PlingBuddy.didRegisterForRemoteNotifications`/`didFailToRegisterForRemoteNotifications`.
- **iOS notification delegate.** `register(with:)` calls `PlingBuddy.installNotificationDelegate(leavingAlone:)` at launch, so a launch tap reaches the SDK, leaving a `FlutterAppLifeCycleProvider` (`FlutterAppDelegate`) in place: it passes every call to every plugin registered with `addApplicationDelegate`, so wrapping it would deliver each call twice and could loop (flutterfire#4026). The plugin's own `userNotificationCenter(...)` methods answer through `PlingBuddy.handleWillPresent`/`handleDidReceive`, only while `center.delegate` is a provider (so not for calls the SDK's delegate forwarded on to it) and only on `notificationDelegateInstance`, so several engines don't answer twice. That's the first registered instance; it's weak, because `FlutterAppDelegate` holds plugins weakly, so when its engine is gone the first live instance asked takes over.
  - A tap that launches a scene-based app also arrives in `scene(_:willConnectTo:options:)` (the plugin registers with `addSceneDelegate`), possibly before any delegate is set; the plugin passes it to `handleDidReceive`, and the SDK reports a response once. It returns false, so other plugins still get the connection.
  - **Push SDKs that take over the delegate.** `firebase_messaging` (checked in 15.2.10, `FLTFirebaseMessagingPlugin.m`) replaces the center's delegate on `UIApplicationDidFinishLaunchingNotification`, unless it's a `FlutterAppLifeCycleProvider`, keeps ours as its original and forwards every `willPresent` to it. Its own notifications then reach the SDK's delegate, which hides them. The developer docs (`docs/flutter/ios-setup.md`) document the AppDelegate setup instead: the app makes its `FlutterAppDelegate` the delegate before the plugins register (so neither wrapper installs) and overrides `willPresent`/`didReceive` to call `handleWillPresent`/`handleDidReceive` first and `super` for the rest.
- **Example extension** (`example/ios/NotificationService/`): bundle id `dk.zaur.notificationapp.NotificationService`, App Group `group.dk.zaur.notificationapp` in both entitlements files and both Info.plists (`PlingBuddyAppGroup`). Its per-configuration xcconfigs include the Pods xcconfig and `Flutter/Generated.xcconfig`, which gives it `FLUTTER_BUILD_NAME`/`FLUTTER_BUILD_NUMBER`, because iOS requires an extension's version to match the app's. Runner's *Embed Foundation Extensions* phase sits before *Thin Binary*; after it, Xcode reports a dependency cycle.

## Testing patterns

- **Dart** (`test/plingbuddy_test.dart`): one parametrized test over the command table (each call's command and JSON arguments, and its decoded answer), plus refused commands, events, the identity token round trip and unsupported platforms. The native side is faked at the channels with `setMockMethodCallHandler` and `setMockStreamHandler`; `tearDown` disposes and pumps, so the event stream's cancel reaches the fake before the next test installs its own. `debugDefaultTargetPlatformOverride` sets the platform; reset it before asserting. The example's widget test fakes the same channels.
- **Real devices:** before a release, and after changing the plugin's channels, the notification delegate wiring or the example, run `docs/internal/real-push-checklist.md` with the Flutter example, its Flutter section included.
- **Kotlin** (`flutter/android/src/test`) and **Swift** (`example/ios/RunnerTests`) run the real native SDK behind the plugin, never initialized, and check what comes out of the channels: a command's JSON answer or error code, an `error` event as `[name, payload]`, and the platform hooks (Android taps; iOS which plugin answers passed-on delegate calls). Robolectric runs at `sdk = [33]`; Mockito mocks only Flutter's bindings.

## Accepted trade-offs

Deliberate choices that reviews shouldn't raise again.

- The example app kept its ids from before the PlingBuddy rename: Android `applicationId`/namespace `dk.zaur.notification_backend_example` (and its `MainActivity` package), iOS bundle ids `dk.zaur.notificationapp` (plus `.NotificationService`) and `dk.zaur.notificationBackendExample.RunnerTests`, and the App Group `group.dk.zaur.notificationapp`. The local `google-services.json` and the Apple App ID and provisioning profile are tied to them, so renaming them would break real tokens.
- On iOS, push SDKs that take over the notification delegate after the plugin registers (`firebase_messaging`) lose their foreground presentation unless the app uses the AppDelegate setup in `docs/flutter/ios-setup.md`. Installing the SDK's delegate after theirs would rely on notification observer order.
