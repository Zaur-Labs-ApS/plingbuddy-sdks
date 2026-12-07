---
paths:
  - "ios/**"
  - "Package.swift"
  - "*.podspec"
  - "spec/**"
  - "docs/ios/**"
---

# The iOS SDK (`ios/`)

Guidance for Claude Code when working on the iOS SDK in `ios/`, the root `Package.swift` and the root podspecs, or on `spec/`, which it implements. Paths are relative to `ios/`, except those that start with a top-level folder or file of the repository (`spec/`, `docs/`, `android/`, `ios/`, `flutter/`, `Package.swift`, `PlingBuddySDK.podspec`, `PlingBuddyExtension.podspec`).

The PlingBuddy iOS SDK: the Swift brain that registers a device with PlingBuddy (the notification service Zaur Labs hosts), keeps it in sync and sends its events, plus the helper for the app's Notification Service Extension. Framework SDKs (Flutter in `flutter/`) are translation layers over its `Bridge`.
- **What it implements** is specified in `spec/` (`api.md`, `bridge.md`, `event-queue.md`, the conformance scenarios), and the design in `docs/internal/design/native-brain.md`.
- **The Android SDK** in `android/` (guidance in `.claude/rules/android.md`) has the same modules under the same names; review the two side by side.
- **History:** the code was copied from `flutter/ios` when the brain moved to native code. Its history before that is found with `git log --follow -C --find-copies-harder -- <file>`.

## Commands

The Swift package's manifest is the root `Package.swift` (Swift Package Manager reads one only at the repository root), with its targets in `ios/Sources/` and `ios/Tests/`. From the repository root:

```sh
xcrun simctl bootstatus <simulator id> -b
xcodebuild test -scheme PlingBuddySDK-Package -destination 'id=<simulator id>' -parallel-testing-enabled NO -derivedDataPath .build/DerivedData
xcodebuild test ... -only-testing:PlingBuddySDKTests/ConformanceTests
PLINGBUDDY_SCENARIO=<name> xcodebuild test ... -only-testing:PlingBuddySDKTests/ConformanceTests   # one scenario
xcodebuild build -scheme PlingBuddySDK -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/DerivedData
xcodebuild build -scheme PlingBuddyExtension -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/DerivedData APPLICATION_EXTENSION_API_ONLY=YES
```

The example app builds with CocoaPods, from `ios/example/`:

```sh
pod install
xcodebuild build -workspace PlingBuddyExample.xcworkspace -scheme PlingBuddyExample -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

- **Sandbox:** `xcodebuild`, `xcrun simctl` and `pod` write outside the project, and the simulator service is blocked by the Claude Code sandbox, so they run outside it.
- **Temporary directories:** commands run with and without the sandbox see different `$TMPDIR`s.
- **Boot first, no parallel testing:** otherwise `xcodebuild` tests on a fresh clone of the simulator, which has hung without booting and otherwise adds about a minute. CI does the same. Pick an iPhone on a recent runtime; `xcrun simctl list devices available` lists the oldest runtime first.
- **One run at a time:** don't edit sources while an `xcodebuild test` is running; it compiles whatever is there.
- **Example project:** the targets and files of `example/PlingBuddyExample.xcodeproj` are added with the `xcodeproj` Ruby gem that CocoaPods ships (a throwaway script in the scratchpad), never by hand-editing `project.pbxproj`. Its `new_target` links `Foundation.framework` by a hardcoded SDK path; remove that.
- **Example ids:** the example uses the Flutter example's bundle ids (`dk.zaur.notificationapp`, `.NotificationService`) and App Group (`group.dk.zaur.notificationapp`), because the Apple App ID and provisioning profile are tied to them. It sets no `DEVELOPMENT_TEAM`; pick your own team in Xcode to run on a device, and don't commit it. The two examples replace each other on a device.
- **Example scenes:** apps built with current SDKs must use the UIScene lifecycle, or they fail to launch. The example starts the SDK in `AppDelegate` and shows its screen from a `SceneDelegate` in the same file, declared in `Info.plist`'s `UIApplicationSceneManifest`.
- **Example backend:** set the example's backend and application with the build settings `PLINGBUDDY_BACKEND_URL` and `PLINGBUDDY_APPLICATION_ID`, which its `Info.plist` reads. `NSAllowsLocalNetworking` lets it reach a local backend over http.

## Layout

- `Sources/PlingBuddyExtension/`, the module the extension links, kept small because of the extension's memory limit of about 24 MB:
  - `State` (the model, and `StateCodec`'s reader; the writer is in the SDK's `StateStore`), and `StateLocation` with `StateFile.read`, the read-only side the extension needs for `EventCredentials`;
  - `EventQueue`, and `EventSender`/`EventReporter`, the one-shot sender;
  - `NotificationEvent`;
  - `PlingBuddyNotificationService`, the extension helper.
  - Its types the SDK uses are `public`: CocoaPods builds the two pods as separate modules and doesn't pass the `-package-name` that `package` access needs. Everything that writes the state stays in the SDK, so the public surface is the model and the reader.
- `Sources/PlingBuddySDK/`, which depends on it (`s.dependency 'PlingBuddyExtension'`, and the target dependency in `Package.swift`):
  - the public `PlingBuddy` API, `Brain`, `SyncEngine`, `BackendClient`, `QueuedEventSender`, `DeviceEvents`, `DataRules`, `Bridge`;
  - the state's writer: `StateStore`, `StateChanges` (the mutators, as extensions of the extension module's `State` and `Record`), `Credentials`, `Json`;
  - the platform glue: `IOSPlatform`, `NotificationCenterDelegate`, `AppNotificationEvents`.
- The root `PlingBuddySDK.podspec` and `PlingBuddyExtension.podspec`: the same sources for CocoaPods. CocoaPods trunk takes no new pods since 2 December 2026, so apps add both with `:git` and the release's tag, which only finds podspecs at a repository's root; hence their place, `ios/` in their paths and the git `source` (ignored for `:path`). `PlingBuddySDK` depends on the extension pod at its own version. Check them with `pod lib lint PlingBuddyExtension.podspec --allow-warnings`, then `pod lib lint PlingBuddySDK.podspec --include-podspecs=PlingBuddyExtension.podspec --allow-warnings`, from the root.
- `Tests/PlingBuddySDKTests/`: XCTest, one file per source file it tests, and the conformance runner in `Conformance/`.
- `example/`: a UIKit app with a Notification Service Extension, on CocoaPods with `:path => '../..'` (the repository root).

## Architecture

The modules mirror the Android SDK's; `.claude/rules/android.md` describes each.

**Swift specifics:**

- **Concurrency.**
  - **The loop:** the brain's async work runs on the main actor. `SyncEngine.requestSync()` replaces the tail of a `Task` chain under an `NSLock`. Each run awaits the previous run's task, so writes go one at a time, in order, across the HTTP call. An actor alone wouldn't do: actors are reentrant at every `await`.
  - **Operations:** `Brain`'s changes to the state run one at a time under `operationLock` (an `NSRecursiveLock` that callers wait on), which also guards `deferredCalls` and `heldCalls` (the calls held while a deletion is pending), so a call from another thread never overtakes their replay.
  - **Deletion outcome:** `Brain.deleteRecipient()` saves the deletion synchronously and returns a `DeletionWaiter`, a lock-guarded set of continuations answered once. iOS 15 has no way to start a `Task` immediately, so the save can't wait for one: the bridge needs it done before `handle` returns.
  - **State:** `StateStore`'s `NSLock` (`OSAllocatedUnfairLock` needs iOS 16) guards every read and change of the state and the file write, and is never held across an `await`. The engine's flags have their own lock, so API calls from any thread are safe.
  - **Timeouts:** `withTimeout` races the operation against `Clock.sleep` with unstructured main-actor tasks. Unlike a task group, it never waits for a slow callback, such as the app's identity token provider, to notice its cancellation.
- **State file:**
  - **Location:** `StateLocation.current()` puts it in `plingbuddy_state/plingbuddy_state-<host bundle id>.json` and the queue in `plingbuddy_events/<host bundle id>/`, both in the App Group container (`PlingBuddyAppGroup` in each target's `Info.plist`), or else in Application Support.
  - **Extension:** it reads the host's bundle id from its containing app's bundle. It has no location without a usable App Group.
  - **Move:** a file only in Application Support moves into the group once there is one, and the events waiting in Application Support's queue move into the group's (`EventQueue.takeEvents`), at every load, since nothing else reads the old queue.
  - **Anchor:** `identifierForVendor`. `PlingBuddy` reads it on the main thread and caches it in `BrainHolder`, because the store reads it under its own lock from any thread.
  - **Before the first unlock** the anchor can be nil and the file unreadable. The store leaves the file alone, and `Brain` keeps the `initialize` it couldn't run, and the calls that change the state after it (`deferredCalls`), and replays them in order on `protectedDataDidBecomeAvailable` or the next `initialize`.
- **Lifecycle:**
  - `IOSPlatform.startLifecycle` counts `initialize` as a foreground unless `applicationState == .background`, then `willEnterForegroundNotification`, never `didBecomeActive`.
  - Before each foreground, it queues `displayed` for the service's notifications found in Notification Center (`AppNotificationEvents.queueDisplayed`), so the round that follows sends them.
- **APNs:**
  - **Token:** concurrent requests share one `registerForRemoteNotifications`. The app forwards the callbacks to `PlingBuddy.didRegisterForRemoteNotifications(deviceToken:)` and `didFailToRegisterForRemoteNotifications(error:)`, which hex-encode the token, lowercase. There's no swizzling.
  - **No answer:** iOS sometimes never calls back. A registration older than 15 s is made again, and a caller that gives up (the bridge's timeout) is removed from the waiting requests.
  - **Environment:** read from `embedded.mobileprovision` (`apnsEnvironment(fromProvisioningProfile:)`). `development` is sent as `sandbox`, anything else, or no profile, as `production`; simulator builds as `sandbox`.
- **Notification delegate:**
  - **Sharing:** `NotificationCenterDelegate.installIfNeeded` wraps the delegate that was there once per process and forwards everything that isn't the service's, and every tap.
  - **Wrappers:** a framework calls `PlingBuddy.installNotificationDelegate(leavingAlone:)` at launch, so a launch tap reaches the SDK before `initialize`. A delegate that passes the calls on by itself (Flutter's `FlutterAppDelegate`) is left in place through `NotificationCenterDelegate.leavesAlone`, and the wrapper answers through `PlingBuddy.handleWillPresent`/`handleDidReceive`.
  - **Foreground:** `ForegroundPresentation.showInForeground` reads the choice from the state file on each notification, as Android's messaging service does, so it holds before `initialize` in the process (a framework installs the delegate at launch), and an ignored `initialize` changes nothing. Nil, or a file that can't be read yet, hides, iOS's default. Tests point `ForegroundPresentation.stateFile` at a throwaway file (`StoredForegroundChoice`).
  - **Reporting:** `AppNotificationEvents` reports `displayed`/`suppressed` in the foreground and `displayed` + `opened` on a tap, deduplicated by request identifier. `ReportedNotificationIds` remembers the ids reported `displayed`, in a file of the app's own.
- **Extension helper:**
  - `PlingBuddyNotificationService.didReceive` returns false for a push without a `notification_id`.
  - It reports `received` through `EventReporter.forCurrentProcess()` and delivers when that's done or after 3 s.
  - The pending delivery is taken under an `NSLock`, so the content handler runs exactly once.
- **Never throws:** `BackendClient` keeps only an error's type, since a platform message can hold a header value. A failed prompt or registration answers "not granted" and reports `permission_error`.
- **Settings alert:** it answers right away when there's no window to show it in, and otherwise when it disappears, however that happens (a button, or another presentation dismissing it).
- **Redirects:** both senders refuse them (`URLSessionTransport` and `EventSender.makeSession`), so a request with the secret never goes to another host.
- **Duplicated on purpose:** the Settings alert's default texts (`IOSPlatform.defaultTitle` and the rest) are the same as Android's in `PlingBuddyPermissionActivity`; change both.
- **No required-reason API:** event ages come from the queue's file names, never file dates, and nothing uses `UserDefaults`. Keep it that way, or the privacy manifests need a reason.

**Privacy:** `Sources/*/PrivacyInfo.xcprivacy` declare what the SDK collects by itself; `docs/ios/privacy.md` explains it. Whoever makes the SDK send another field automatically must add it to both, and to `docs/flutter/privacy.md`.

## Testing patterns

- **Conformance:** `ConformanceTests` runs every scenario in `spec/conformance/*.json` (found from `#filePath`) in one test method, failing per scenario with its name. It fails when it finds no scenario files, or a file without scenarios.
  - `ConformanceRun` drives the real `Brain` on the main actor, with `FakeBackend`, `FakePlatform` and `FakeClock`, all isolated to the main actor.
  - **Settling:** the runner yields on the main actor and wakes due sleepers until 60 yields in a row see no `Activity`. Every fake counts what it does, so a fake that does work off the main actor would end the settling too early.
  - **Relaunch:** it drops the ended process's sleepers and held requests unwoken.
  - **Generated:** the JSON comes from `spec/conformance/generate_scenarios.py`; change a scenario there and rerun it, never the JSON by hand (CI checks).
- **Fakes:**
  - The platform tests pass `IOSPlatform` a `FakeNotificationCenter`. The test runner has no app bundle, so `UNUserNotificationCenter.current()` crashes it.
  - `BackendClientTests` uses `SteppedClock` for pause deadlines.
  - The extension tests use `StubURLProtocol` for the one-shot sender and throwaway directories for the queue.
- **The entry point:** tests build `Brain` with fakes (`BrainTests`, the conformance runner) rather than calling `PlingBuddy`, whose `initialize` touches `UNUserNotificationCenter.current()`; the test runner has no app bundle, so that crashes it. `PlingBuddy` is a thin forwarder; its hooks are covered through `NotificationCenterDelegate` and `IOSPlatform`.
- **Async tests:** XCTest assertions can't contain `await`; assign the result first.
- **Real devices:** the tests fake APNs, the notification delegate and the extension. Before a release, and after changing the notification delegate, the extension or the state file, run `docs/internal/real-push-checklist.md` on an iPhone.

## Accepted trade-offs

Deliberate choices that reviews shouldn't raise again.

- The design's own trade-offs (`docs/internal/design/native-brain.md` section 11):
  - The identity token is in memory only, so a relaunch needs the provider.
  - A field the backend refuses is dropped and only reported.
  - The device can't check the tag limit across devices; the backend refuses a call past it.
  - There's no rotation of the installation id and secret.
  - A leaked installation id can confirm that the installation exists.
  - The app is the authority on the user: an import that sets a user on an SDK device lasts until the device's next call, unless the app logs that user in.
  - A push token names the device: any installation sending a known token takes it from the row holding it, a live installation included, and that device gets no campaigns until its next check-in takes it back.
  - A push token claims an unclaimed import's device row and history once (first come, first served), never its user. An import is only claimed by an installation's first call.
  - An app with imported devices that doesn't pass its user to `initialize` moves its claimed device through a new anonymous recipient once.
  - A removed App Group starts a new installation.
  - The credentials are in the state file, excluded from backup, not in the Keychain the backend's changelog suggests (design 4.1): one file restores everything together or nothing, the extension reads it without Keychain sharing, and the device anchor makes sure a copy on another phone is never used.
- Calls held while a deletion is pending live in memory, so a relaunch before it ends loses them; the app passes its user and data to the next `initialize` anyway.
- A one-shot event report that read the state just before a deletion was saved can reach the backend after the delete; nothing waits for it (on iOS it's another process). The backend then answers `400` and the batch is dropped, so it can't recreate or move anything (`spec/api.md`, *Deleting the recipient*).
- The event queue has no lock, so the app, its extension and the retrying sender can send the same event, and two adds at the cap can each drop an old event. The backend accepts duplicates, and a lock in the App Group risks `0xdead10cc`.
- The event queue orders and expires events by the device clock at creation.
- The one-shot reporters send an event once even if it couldn't be queued, and ignore `Retry-After`: at most one request per push.
- The catch-up, the rate-limit pauses and the event retry timer live in memory, so a relaunch sends right away even inside a wait.
- Push SDKs that take over the notification delegate after `initialize` lose their foreground presentation unless the app sets its own delegate and answers through `PlingBuddy.handleWillPresent`.
- The SDKs send `app_launched` or `app_resumed` for a foreground, never `app_opened`, although the backend's `SDK_CHANGELOG.md` says to send `app_opened` too. The backend keeps accepting it from older SDKs.
- The launch mark is set even when `app_launched` couldn't be queued, so that process reports no launch. Setting the mark only after a successful write would report the launch at a later resume instead, at the wrong time. Losing the event is what every other event does when the queue can't be written.
