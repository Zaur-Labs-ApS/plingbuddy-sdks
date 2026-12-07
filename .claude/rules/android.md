---
paths:
  - "android/**"
  - "spec/**"
  - "docs/android/**"
---

# The Android SDK (`android/`)

Guidance for Claude Code when working on the Android SDK in `android/`, or on `spec/`, which it implements. Commands run from `android/`, and paths are relative to it, except those that start with a top-level folder of the repository (`spec/`, `docs/`, `android/`, `ios/`, `flutter/`).

The PlingBuddy Android SDK: the Kotlin brain that registers a device with PlingBuddy (the notification service Zaur Labs hosts), keeps it in sync, sends its events, and shows the service's push notifications. Framework SDKs (Flutter in `flutter/`) are translation layers over its `Bridge`. The behaviour it implements is specified in `spec/` (`api.md`, `bridge.md`, `event-queue.md`, the conformance scenarios), and the design in `docs/internal/design/native-brain.md`. The iOS SDK in `ios/` (guidance in `.claude/rules/ios.md`) has the same modules under the same names; review the two side by side.

The code was copied from `flutter/android` when the brain moved to native code. Its history before that is found with `git log --follow -C --find-copies-harder -- <file>`.

## Commands

All from `android/`.

```sh
./gradlew :plingbuddy-android:testDebugUnitTest                       # all unit tests, conformance included
./gradlew :plingbuddy-android:testDebugUnitTest --tests '*ConformanceTest*'
./gradlew :plingbuddy-android:testDebugUnitTest --tests '*StateStoreTest.aCorruptFileIsSetAsideAndTheQueueEmptied'
./gradlew :plingbuddy-android:connectedDebugAndroidTest               # the device tests, on a running emulator or device
./gradlew :example:assembleDebug                                       # the example app
./gradlew :example:installDebug -PbackendUrl=http://10.0.2.2:8000/ -PapplicationId=<application id>
```

- Gradle needs JDK 17 or 21; it fails on JDK 25 with only the version number as its error. Point `JAVA_HOME` at one, e.g. `/opt/homebrew/opt/openjdk@21`.
- A build needs the Android SDK: `ANDROID_HOME`, or a gitignored `local.properties` with `sdk.dir=...`.
- `./gradlew` writes to `~/.gradle`, which the Claude Code sandbox refuses, so it runs outside the sandbox.
- The Gradle wrapper pins `distributionSha256Sum`. When bumping Gradle, take the new value from `https://services.gradle.org/distributions/gradle-<version>-all.zip.sha256` and run `./gradlew wrapper --gradle-version <version> --distribution-type all --gradle-distribution-sha256-sum <sum>`.
- The Android Gradle Plugin and Kotlin versions in `build.gradle.kts` match the Flutter example's (`flutter/example/android/settings.gradle.kts`), which includes this build; change them together.
- The example's `applicationId` is the Flutter example's, `dk.zaur.notification_backend_example`, so the same local `google-services.json` (kept out of git) gives it real tokens. The two examples replace each other on a device.
- The example applies the google-services plugin only when `example/google-services.json` exists, so CI and clones still build; the SDK then gets no FCM token.
- **A local backend sees the emulator's requests with the host `10.0.2.2`.** Unless its `ALLOWED_HOSTS` has it, Django answers `400` (`DisallowedHost`), which the SDK reports as `request_refused` and stops until the next `initialize`. Either add it there, or run `adb reverse tcp:8000 tcp:8000` and use `-PbackendUrl=http://localhost:8000/`.
- `HttpURLConnection` follows the app's network security config, so a plain-http local backend (`http://10.0.2.2:8000/` from the emulator) needs cleartext allowed. The example's debug build allows it for every host (`example/src/debug/res/xml/network_security_config.xml`); without it, sends fail with a `CLEARTEXT` error in `adb logcat -s plingbuddy`.

## Layout

- `plingbuddy-android/`: the library, artifact `com.plingbuddy:plingbuddy-android` on Maven Central, namespace and package `dk.zaur.plingbuddy.sdk` (the group changed in 1.1.0, the package didn't). The group and the project name are what the Flutter example's composite build substitutes by.
    - Publishing is the Vanniktech plugin's `mavenPublishing` block: POM, sources and javadoc jars, signing (`signAllPublications`, so an unsigned publish fails, `publishToMavenLocal` too) and the Central Portal upload. Its 0.36+ needs Android Gradle Plugin 8.13 and Gradle 9.0, so it stays on 0.35.0 until AGP and both Gradle wrappers (this build's and the Flutter example's, which includes it) are bumped together.
    - **Dependency verification:** `gradle/verification-metadata.xml` holds the sha256 of every plugin and library Gradle resolves, and Gradle refuses one that doesn't match (Robolectric's `android-all` jars aren't among them: Robolectric downloads them itself at test time, so they never reach the release build), since the release runs this build with the signing key. After adding or bumping a dependency or plugin, regenerate it with `./gradlew --write-verification-metadata sha256 :plingbuddy-android:testDebugUnitTest :plingbuddy-android:assembleDebugAndroidTest :example:assembleDebug :plingbuddy-android:assembleRelease :plingbuddy-android:javaDocReleaseJar :plingbuddy-android:sourceReleaseJar :plingbuddy-android:generatePomFileForMavenPublication :plingbuddy-android:generateMetadataFileForMavenPublication`, then add by hand the `aapt2` jars of the platforms this machine isn't, so all three (`-osx`, `-linux`, `-windows`) are there, from `https://dl.google.com/android/maven2/com/android/tools/build/aapt2/<version>/`: Gradle records only this machine's, CI runs on Linux and developers on macOS. Review the diff: a changed checksum for an unchanged version is an alarm. Only this build is verified; the Flutter example's, which includes it, isn't.
    - A type from a dependency in a public signature makes it `api`, not `implementation`, so it's on the app's compile classpath from Maven Central: `firebase-messaging`, for `PlingBuddyMessaging.handleMessage(context, RemoteMessage)`. The composite build doesn't show a missing one.
- `example/`: a minimal app on plain Android views.

## Architecture

**Public API** (`PlingBuddy.kt`): a process-wide object. `initialize(context, configuration, ...)` creates the `Brain` on first use, only in the app's main process (`isMainProcess`: `Application.getProcessName()` on API 28+, `runningAppProcesses` by pid before), and registers the tap callbacks. Every other operation reports `not_initialized` before it. Suspend functions have callback overloads. `PlingBuddyBridgeTarget` forwards the bridge's commands to it.

**Brain** (`Brain.kt`): the operations of `spec/api.md` on the desired state. Each validates with `DataRules` (throws `InvalidArgument`, reported, nothing stored), changes the `State` through the `StateStore`, and asks the `SyncEngine` to sync. None waits on the network; `deleteRecipient` saves the deletion and returns a `Deferred` with its outcome, which `PlingBuddy.deleteRecipient` awaits (the bridge needs the save done before `handle` returns). The changes run one at a time under `operationLock` (a `ReentrantLock` that callers wait on), which also guards `deferredCalls` and `heldCalls`, so a call from another thread never overtakes their replay.
- **Held calls:** while a deletion of the recipient is pending, every state-changing call goes to `heldCalls` and is applied when the engine ends the deletion through `endDeletion` (deleted or refused), which runs the end and the replay under `operationLock`. `initialize` applies only its same-scope configuration then, and holds the rest. A deletion found at a relaunch's `initialize` holds the calls too.

**State** (`State.kt`, `StateStore.kt`):
- One JSON file, `noBackupFilesDir/plingbuddy_state.json`, written atomically (`.tmp`, `fd.sync()`, rename) under one `ReentrantLock` that never waits on the network.
- `State` holds the scope, the installation id and secret (`Credentials`: `UUID.randomUUID()` and `SecureRandom`), the revision, the configuration, the desired state, the last accepted values, the last permission, a pending deletion (`deletion`), `awaitingForeground` and the device anchor.
- `putUnconfirmed` is set in the saved update that takes a snapshot and cleared by a 2xx; a 400 puts back the value from before the snapshot (`Snapshot.followedUnconfirmed`). While it's set, `needsSending` sends, because a stored `PUT` whose answer was lost (a logout) may have moved the device off the accepted user (`spec/api.md`, *Unconfirmed*).
- The record's entries carry dirty marks as counters (`nextMark`), never value comparisons: a key marked again while a `PUT` is in flight stays dirty after its answer.
- `load()` answers `LOADED`, `MISSING` or `UNAVAILABLE`. `UNAVAILABLE` covers a file that can't be read and, through `isStorageUnlocked` (`UserManagerCompat.isUserUnlocked`), direct boot before the user's first unlock, when credential-encrypted storage makes the file look missing; starting a new state then would later overwrite the real one. `Brain` keeps that `initialize`, and the calls that change the state after it (`deferredCalls`), and replays them in order from the next `initialize` or `storageBecameAvailable()`, which `PlingBuddy.createBrain` calls from a one-shot `ACTION_USER_UNLOCKED` receiver, like iOS's `protectedDataDidBecomeAvailable`. A corrupt file or unknown version is renamed `.corrupt` and the event queue emptied. Another device's `ANDROID_ID` starts a new installation that keeps the desired state, and empties the queue.
- `StateStore.peek(file)` reads it without the lock for components without the brain: `EventReporter` (`EventCredentials.from`, only once accepted) and the messaging service (`showNotificationsInForeground`).

**Sync engine** (`SyncEngine.kt`):
- **The loop.** It runs under a `kotlinx.coroutines` `Mutex`, which stays held across the HTTP call and is fair, so writes go one at a time, in order. `requestSync()` posts one run to the main dispatcher per turn, which is what merges calls made together.
- **Each iteration:**
  1. Read the device facts. The token waits at most 15 s; when it can't be read, the last accepted token is sent instead of null.
  2. Record a permission change.
  3. Decide whether anything differs from the last accepted values, or a check-in is due.
  4. Take and persist a snapshot (`updateSaved`, the revision + 1), then `put` it.
- **Answers:** a 2xx accepts it, a 409 takes the stored revision, a 400 goes through `refused` (`spec/api.md` *Refusals*), and a 404 starts at most one new installation per `initialize`. Anything else schedules the catch-up: one timer, 30 s doubling to 15 minutes, or `Retry-After`.
- **Identity:** tokens are in memory, in `identityTokens`, cleared on every user or scope change; a provider answer that arrives after a clear isn't kept (`tokenGeneration`). The provider is asked once per refused snapshot. `askProvider` tells a token, no token and a failure apart (`ProviderAnswer`): after a refusal, no token is a setup error that stops until the next login, while a failure (a throw, reported by its type only, or a timeout) is left to the catch-up.
- **A `401` or `403` without an identity `error_code`** (a proxy or firewall in between) is reported as `access_denied` and caught up, not as `server_error`.
- **Stops:** stopped loops (`Stop.UNTIL_INITIALIZE`, `UNTIL_LOGIN`) restart on the next `initialize`, or for `UNTIL_LOGIN` also `login` and `logout`, which needs no token. `generation` counts those calls: an answer to a request sent before one of them never stops the sync or drops its identity token.
- **Deleting the recipient** (`spec/api.md`, *Deleting the recipient*): while `State.deletion` is set, `deletionStep` decides each turn of the loop: a finishing `PUT` when the accepted user isn't the deletion's or `State.putUnconfirmed` is set, then the `delete-recipient` request, or refused when a refused login reverted the user. The `PUT` and the delete share `sendWithIdentity`, the identity flow. `204`/`404` calls `State.forgetDeletedUser` (new credentials, anonymous, empty record and device properties, `awaitingForeground`) and empties the queue; `needsSending` then waits while `awaitingForeground` is set and the new installation has nothing from the app (`State.hasAppData`), until `foreground()` clears it; operations don't touch the flag. Waiters are numbered, so a run answers `pending` only to callers who asked before it started. While a deletion is pending, `EventCredentials.deletionPending` makes `QueuedEventSender` skip its rounds and the one-shot reporters only queue, stamped with the doomed installation so a late one is removed as another installation's after the reset; `delete()` first waits for a round already in flight (`QueuedEventSender.awaitRunningRounds`). `deleted()` empties the queue before it saves the forgotten user, so a kill in between leaves the deletion pending, and the next launch finishes it. `deletionRefused()` drops the deletion with `updateSaved` and puts it back when that save fails, setting `unsavedRefusal`, which the next run handles before the stop check; the end tells `endDeletion` whether the deletion ended, and only then are the held calls applied. `Brain.requestDeletion` saves the deletion with `updateSaved` too, and refuses one it can't save.
- **Refusals** undo only what's unchanged since the snapshot: entries by their mark, the user only if it's still the refused one, and the device properties only if they're still the refused ones. A refusal that leaves the next request the same (the accepted user refused, or empty device properties) stops the loop, which would otherwise send it again right away.
- **Never throws:** `BackendClient` turns any transport exception into `Unreachable`, keeping only its type, since a platform message can hold a header value. `PlingBuddy.scope` has a `CoroutineExceptionHandler` that logs the type of anything unexpected. A provider's or token source's own `CancellationException` counts as no answer; only the SDK's own cancellation ends a run.

**Backend client** (`BackendClient.kt`, `HttpTransport.kt`): a 20 s timeout per attempt; a network error, timeout, 502, 503 or 504 is retried after 0.5 s and 2 s. A 429 pauses its `Budget` (`REGISTRATION` or `EVENTS`) until `Retry-After` (whole seconds, default 60 s, kept within 1 s to 1 h); a pause ends at its deadline, and a shorter wait never cuts a longer one short. `UrlConnectionTransport` never follows redirects, and a timeout or cancellation closes the connection, because interrupting the thread doesn't end a blocked `HttpURLConnection` read.

**Events:** the queue's format is in `spec/event-queue.md`, and only there.
- `EventQueue` keeps one file per event in `noBackupFilesDir/plingbuddy_events/`.
- `EventReporter` is the one-shot sender of the messaging service, the dismiss receiver and taps: it queues, then sends once on `nativeReportExecutor`.
- `QueuedEventSender` is the brain's retrying sender. It runs after every run of the sync loop, one round at a time; a request during a round gives exactly one more.
- `DeviceEvents` queues `app_launched` (the process's first foreground) or `app_resumed` (a later one), permission changes and `token_refreshed`. The mark is in memory, one `DeviceEvents` per `Brain`, so a new process launches again.

**Platform glue** (`AndroidPlatform.kt`, `PlingBuddyPermissionActivity.kt`, `Taps.kt`):
- **Tokens:** `AndroidPlatform` fetches FCM tokens through `TokenSource`. Concurrent calls share one fetch, and one older than 15 s is replaced.
- **Lifecycle:** `ProcessLifecycleOwner` `ON_START` is a foreground, replayed to an observer added later. The check-in is the process's first.
- **Permission:** `NotificationPermission` tells `notDetermined` from `denied` with two marker files in `noBackupFilesDir`, because Auto Backup would restore a SharedPreferences flag.
  - `PermissionPrompter` starts the transparent, unexported `PlingBuddyPermissionActivity`. That activity prompts or shows the Settings dialog, receives `onRequestPermissionsResult` itself, and keeps a pending request across a rotation (`KEY_REQUESTING`).
  - Concurrent callers share one prompt.
  - An activity that doesn't start within 3 s, for example from the background, answers the callers. That timeout belongs to its own prompt, so it never answers a later one.
  - The default dialog texts are duplicated in the iOS SDK; keep them in step.
- **Taps:** `Taps` registers `ActivityLifecycleCallbacks` and looks at each activity's intent when it's created and resumed. `PlingBuddy.handleIntent(context, intent)` is for `onNewIntent`. It removes the extras and skips `FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY`, and an intent without the `TapKey`: a random key per install, in `noBackupFilesDir`, that `NotificationDisplayer` puts in every tap intent. The launch activity is exported, so another app could start it with a made-up tap, but no app can read a `PendingIntent`'s extras. Not `SeenNotificationIds`: it keeps only 100 ids, so a tap on an older notification still in the tray would be lost.

**Bridge** (`Bridge.kt`): `spec/bridge.md`. JSON text in and out, results and events on the main thread. Events wait in a buffer of at most 50 while no listener is attached; an open identity token request is kept apart and expires after 10 s. A reply with `failed: true`, or no reply in time, makes the provider throw `IdentityTokenRequestFailed`, which `askProvider` counts as a failure without reporting it again (the wrapper reported it).

**Notifications** (`PlingBuddyMessaging.kt`, `NotificationDisplayer.kt`, `PushMessage.kt`, `NotificationImageLoader.kt`, `SeenNotificationIds.kt`, `NotificationDismissedReceiver.kt`, `AppForeground.kt`). The backend sends FCM data-only messages, which Android doesn't show by itself, so the SDK does, with no app code:

- **Messages.** `PlingBuddyMessagingService` calls the public `PlingBuddyMessaging.handleMessage(context, message)`, which apps with their own messaging service call instead. It returns false for a message without a `notification_id` (another sender's) or with no title or body.
  - `received` is queued before `NotificationDisplayer.show`, then the outcome (`displayed`, or `suppressed` with its reason), and both are sent together on `nativeReportExecutor`. FCM delivers one message at a time, so a send on its thread would hold up the next push.
  - A `notification_id` that isn't a UUID is still shown, but never reported.
- **`PushMessage.from`** reads `data` (`notification_id`, `title`, `body`, `image`). A `notification` block is never read, and blank values count as missing.
- **`NotificationDisplayer.show`**, in order:
  1. No title or body: `Ignored`.
  2. An id `SeenNotificationIds` has: `Duplicate`.
  3. Notifications disabled: `Suppressed`. This is checked before the channel is created, because for an app targeting 12L or lower, creating the first channel prompts.
  4. Channel importance `NONE`: `Suppressed`.
  5. The configuration hides notifications in the foreground and `isAppInForeground` (FCM's own check): `Suppressed(FOREGROUND)`.
  6. Load the picture and `notify(tag = notification id, 0, ...)`. A `RuntimeException` from `notify` gives `Failed`.
  - A posted id is recorded only after `notify`, so a killed process can show a copy.
- **Intents.** The tap `PendingIntent` opens the launch activity with `EXTRA_NOTIFICATION_ID` and `CLEAR_TOP | SINGLE_TOP`. Each intent gets the notification id as its identifier (Android 10+) and its hash as the request code. It's never a data URI, which frameworks read as a deep link.
  - The delete intent goes to `NotificationDismissedReceiver` (`goAsync()`, `finish()` in a `finally`) for `dismissed`.
- **`SeenNotificationIds`** keeps the last 100 ids in its own SharedPreferences file, under a process-wide lock, written with `commit()`.
- **`HttpsImageLoader`** takes https only, gives up after 5 s and 5 MB, and scales to 1024 px. Any failure means a text-only notification, and `show()` blocks, so never call it on the main thread.
- **The channel** is `plingbuddy_default`, `IMPORTANCE_HIGH`. Apps override its name, small icon and colour by resource name: `plingbuddy_channel_name` (translated in `values-da`/`-sv`/`-nb`/`-fi`/`-de`), `drawable/plingbuddy_ic_notification`, `plingbuddy_color`.

**Privacy**: `docs/android/privacy.md` holds the Play Data safety table and what the SDK keeps on the device. Whoever makes the SDK send another field automatically must add it there and to `docs/flutter/privacy.md`.

## Testing patterns

- Tests run under Robolectric at `sdk = [33]` (JUnit 4 through the vintage engine), with hand-written fakes at the boundaries (`FakeTransport`, `FakeBackend`, `FakePlatform`), no mocking library.
- **Conformance** (`conformance/`): `ConformanceTest` is a `ParameterizedRobolectricTestRunner` over every scenario in `spec/conformance/*.json`. Gradle passes the directory as the `plingbuddy.conformance.dir` system property, with `inputs.dir`, so a changed scenario reruns.
  - Scenario names are found by regex, because org.json only works inside the sandbox. Each run checks that its scenario has that name, so a `"name"` key elsewhere in a file fails loudly instead of shifting the scenarios, and a file where none are found fails too.
  - `ConformanceRun` drives the real `Brain` on a `StandardTestDispatcher`: `runCurrent()` settles and `advanceTimeBy` moves the clock.
  - It uses `FakeBackend`, a model of the installations API with scripted and held answers, and `FakePlatform`.
  - A scenario that fails here and passes on iOS is a bug in one SDK, never a reason to fork the scenario.
  - The JSON is generated by `spec/conformance/generate_scenarios.py`: change a scenario there and rerun it, never the JSON by hand (CI checks).
- **Device tests** (`plingbuddy-android/src/androidTest/`, AndroidX Test on JUnit 4) cover what Robolectric can't show: the data rules on ICU's regex engine (`DataRulesDeviceTest`) and a push posted through the real notification manager (`PushNotificationDeviceTest`). They need a running emulator or device and aren't in CI; run them after touching a pattern, notifications or the manifest, and before a release with `docs/internal/real-push-checklist.md`. Start an emulator with `~/Library/Android/sdk/emulator/emulator -avd <name> -no-window`; `adb` is in the SDK's `platform-tools`.
- The brain's other tests (`StateStoreTest`, `BrainTest`, `BackendClientTest`, `BridgeTest`, `PlatformGlueTest`, `DataRulesTest`) cover what scenarios can't reach: the state file and direct boot, retries and pauses, the bridge's command table and buffering, the permission activity, token sharing, taps and the main-process check.
- **Regular expressions run on another engine on devices.** Robolectric uses the JVM's `java.util.regex`; Android hands patterns to ICU, which refuses some JVM syntax, such as the `(?U)` flag, with a `PatternSyntaxException`, and its `\s` already includes Unicode separators. A new pattern needs a case in `DataRulesDeviceTest`, run on an emulator.
- **Notifications:**
  - The notification tests check Robolectric's `NotificationManager`. `registerLaunchActivity()` adds a launcher activity, since the test app has none, and `FakeImageLoader` replaces the download.
  - Build FCM messages with `RemoteMessage.Builder(...).setData(...)`.
  - `"Aa"` and `"BB"` have the same `hashCode()`, which tests the `PendingIntent` identifier.
- **Event queue:**
  - The tests pass `EventQueue` a `clock`. `FakeTransport` replaces the one-shot sender's network.
  - Queue files are named `<ms>-<random UUID>`, so events queued in the same millisecond come back in random order. Compare their types sorted, never by index.
- **Permission activity:** `PlatformGlueTest` sets `applicationInfo.targetSdkVersion = 33`, because the test manifest declares none. It runs suspend calls with `Dispatchers.Unconfined` and idles the main looper.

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
- Calls held while a deletion is pending live in memory, so a relaunch before it ends loses them; the app passes its user and data to the next `initialize` anyway.
- A one-shot event report that read the state just before a deletion was saved can reach the backend after the delete; nothing waits for it (on iOS it's another process). The backend then answers `400` and the batch is dropped, so it can't recreate or move anything (`spec/api.md`, *Deleting the recipient*).
- Each Kotlin file that logs declares its own private `TAG = "plingbuddy"` instead of sharing one constant.
- The event queue has no lock, so two senders can send the same event, and two adds at the cap can each drop an old event. The backend accepts duplicates.
- The event queue orders and expires events by the device clock at creation.
- The one-shot reporters send an event once even if it couldn't be queued, and ignore `Retry-After`: at most one request per push, well inside the per-installation limit.
- The catch-up, the rate-limit pauses and the event retry timer live in memory, so a relaunch sends right away even inside a wait; the backend answers another 429.
- Android ensures the notification channel on every push, an extra system call per message, which also renames the channel after a language change.
- The SDKs send `app_launched` or `app_resumed` for a foreground, never `app_opened`, although the backend's `SDK_CHANGELOG.md` says to send `app_opened` too. The backend keeps accepting it from older SDKs.
- The launch mark is set even when `app_launched` couldn't be queued, so that process reports no launch. Setting the mark only after a successful write would report the launch at a later resume instead, at the wrong time. Losing the event is what every other event does when the queue can't be written.
