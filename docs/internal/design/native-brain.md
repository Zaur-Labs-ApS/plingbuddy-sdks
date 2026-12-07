# Design: the SDK brain moves to native code

Status: **done** (design decided 2026-10-27, started 2026-10-28, done 2026-10-28; opened as three stacked pull requests, because CodeRabbit reviews at most 150 files per pull request). The agent sets this line to **in progress** with the phase 0 tick, ticks **Progress** (section 12) as phases land, and sets it to **done** in the commit before the pull request is opened (9.2).

This doc is the **guideline** for the one agent that carries out the migration, and for the user who reviews it. It's a **living doc**: it changes as the work teaches us things (9.1). The backend's side is `docs/design/installations-api.md` in the backend repo ([on GitHub](https://github.com/Zaur-Labs-ApS/plingbuddy/blob/main/docs/design/installations-api.md)), which a separate backend session implemented on the backend's `main` on 2026-10-28; `installations-api.md` below means that file. The backend checkout is `../plingbuddy` next to the main checkout of this repo; from a worktree elsewhere (emdash puts them under `~/emdash/worktrees/`), use the main checkout's sibling by its absolute path. "The backend checkout" below means that folder. Sections 1 to 8 are the design, 9 how the work is done, 10 the agent's rules, 11 the trade-offs and risks, and 12 the progress list.

## 1. Decision

Today the Flutter SDK keeps its brain in Dart: registration state, the write queue, catch-up and backoff, user switching, rate limits and the event sender. The native code already does everything that must run without Flutter: Android notifications, the iOS Notification Service Extension, the notification delegate, the event queue and one-shot event sends. Every new framework would need all of that again, plus a copy of the brain.

So:
1. **The brain moves into two standalone native SDKs**, Kotlin in `android/` and Swift in `ios/`, each with a public API that native apps use directly.
2. **Framework SDKs become translation layers** over a framework-neutral **bridge** defined once in `spec/bridge.md`. Flutter is the first, and future frameworks plug into the same bridge.
3. **The SDK API becomes the installations API** (`installations-api.md`): a device-made id and secret, and one idempotent `PUT` of the device's whole desired state.
4. **A shared conformance suite** (`spec/conformance/`) runs the same scenarios against both brains, so the two copies can't drift apart.

Why native-first rather than a shared engine (KMP, Rust, C++): every commercial push SDK checked (OneSignal, Airship, Braze, Customer.io) writes the brain in Swift and Kotlin and wraps it per framework. A ~1500-line core is cheaper to write twice than a cross-language toolchain is to run; Dropbox abandoned shared C++ in 2019 for that reason. Revisit KMP only if the core grows a lot. (Measured when the migration was done, 2026-10-29: the SDKs' sources are 4,363 lines of Kotlin and 4,029 of Swift, notifications and platform glue included, so the doubled code is well past that estimate. The conformance scenarios are what keeps the two in step; weigh a shared engine again before the next large feature.)

## 2. Goals and non-goals

Goals:
- One brain per platform, identical in behaviour, proven by the conformance suite.
- Native apps can use the SDKs directly, and the SDKs are tested without Flutter.
- Flutter keeps its features with no brain of its own.
- Adding a framework means writing a translation layer against `spec/bridge.md` and nothing else.
- Identity verification (identity tokens) and tags, which the backend supports and the Flutter SDK doesn't yet.
- All of it in one pull request to `main`, with every CI command passing locally.

Non-goals: publishing to Maven Central, CocoaPods trunk, SPM tags or pub.dev; a second framework SDK; new product features (in-app messages, inbox, deep-link handlers); changing the backend from this project.

## 3. Architecture

```
 Flutter │ React Native │ Unity │ Capacitor │ …        translation layers
─────────┴──────────────┴───────┴───────────┴─────
  Bridge (Kotlin)                 Bridge (Swift)       JSON commands + events, spec/bridge.md
  Android SDK (Kotlin)            iOS SDK (Swift)      public API, brain, platform glue
                                  + PlingBuddyExtension (small module the extension links)
──────────────────────────────────────────────────
              Installations API (/sdk/v1/)
```

Repo layout:

```
Package.swift      the iOS SDK's Swift package `PlingBuddySDK` (SwiftPM reads a manifest only at the repo
                   root); its targets, including the test target, point into ios/
spec/              api.md, bridge.md, event-queue.md, conformance/*.json: the single source of truth
android/           the Android SDK: library module :plingbuddy-android, example app, tests, README
ios/               the iOS SDK: Sources/, Tests/, two podspecs, example app, README
flutter/           the Flutter plugin, as a translation layer
docs/internal/design/ this doc
.claude/rules/     android.md, ios.md, flutter.md: each SDK's guidance for Claude Code, loaded by path
```

**Names.** No native pod, SPM product, target or module may equal `plingbuddy` or `plingbuddy_extension` ignoring case. The Flutter plugin keeps the name `plingbuddy`, and macOS's default file system ignores case, so two such pods would share build directories.
- iOS: the SDK is `PlingBuddySDK` (package, pod, product, module), and the extension module is `PlingBuddyExtension`.
- The extension's helper class is `PlingBuddyNotificationService`. A Swift type named like its module breaks qualified names.
- Android: the artifact is `com.plingbuddy:plingbuddy-android` (before 1.1.0, `dk.zaur:plingbuddy-android`) with the namespace `dk.zaur.plingbuddy.sdk`, so it doesn't clash with the plugin's `dk.zaur.plingbuddy`.

## 4. The native brain

Both SDKs have the same modules under the same names, so a reviewer can read them side by side.

| Module | Job |
|---|---|
| `PlingBuddy` | The public entry point, a process-wide singleton. Never throws to the app. |
| `Configuration` | Application id, base URL, foreground presentation, the locale switch, the identity token provider. Persisted without the provider (a callback) and without tokens. |
| `StateStore` | Everything persisted (4.1). |
| `SyncEngine` | Reconciles the desired state with the backend (4.3). |
| `BackendClient` | HTTP: timeouts, retries, `Retry-After`, the two rate-limit budgets (registration, events), the identity header. |
| `EventQueue`, `EventSender` | Today's on-device queue and one-shot senders, plus the retrying sender that was Dart's `EventService`. |
| `DeviceEvents` | `app_launched`/`app_resumed`, permission changes, `token_refreshed`. |
| `Bridge` | The framework-neutral command API (section 6). |
| Platform glue | Android: FCM token source, `PlingBuddyPermissionActivity`, `PlingBuddyMessaging`, `NotificationDisplayer`, taps and dismissals. iOS: APNs registration, permission and Settings alert, `NotificationCenterDelegate`, `AppNotificationEvents`. Mostly today's code. |

On iOS the extension links only `PlingBuddyExtension`, because of the extension's memory limit of about 24 MB. That module holds the `StateStore` reader, `EventQueue`, `EventSender`, the notification event types and `PlingBuddyNotificationService`. `PlingBuddySDK` depends on it in both build systems (`s.dependency 'PlingBuddyExtension'`, and the target dependency in `Package.swift`). Today's `PLINGBUDDY_EXTENSION_MODULE` flag is dropped, because it only existed to compile the extension's sources into the plugin's pod.

### 4.1 State store

It holds the scope (application id + base URL), the installation id and secret (`installations-api.md` §2), the revision, the configuration, the desired state (4.2), the last accepted values, whether the installation has ever been accepted, the last permission status, a pending deletion of the recipient and whether the installation waits for the next foreground after one (`spec/api.md`, *Deleting the recipient*), and the device anchor (below). It also has a schema `version`. The installation id and secret come from the device's cryptographic random source: Kotlin `SecureRandom` (with `UUID.randomUUID()` for the id), Swift `SecRandomCopyBytes` (with `UUID()`), never a general-purpose random generator.

**Storage.** One JSON file, never backed up, written atomically: `<name>.tmp`, sync to disk, rename. One file means everything is restored together or not at all.
- Android: `noBackupFilesDir`, which is left out of cloud backup and device transfer.
- iOS: a directory of its own, `plingbuddy_state/`, in the App Group container when there is one, otherwise in Application Support.
  - `isExcludedFromBackup` goes on the **directory**, not the file: the rename replaces the file, so a flag on the file would be lost on the first write.
  - Every file is written with `.completeFileProtectionUntilFirstUserAuthentication`, so the extension can read it on a locked phone after the first unlock.
  - Not `UserDefaults` (backed up) and not the keychain (it survives an uninstall). `installations-api.md` §2 names the Keychain; this file plus the device anchor meets the same goal, credentials that are never used from another phone, and this section wins (9.1).
  - The file name contains the host app's bundle id, so two apps sharing one App Group don't share state. The event queue in an App Group is split the same way (`plingbuddy_events/<bundle id>/`). The extension reads the host's bundle id from its containing app (`Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent())`), not by trimming its own id.
  - If the file is only in Application Support and an App Group now exists (an app update added the extension), it moves into the group, and so do the events waiting in the Application Support queue. If the App Group disappears, the device starts a new installation.
- **The event queue** is never backed up either, as today: Android `noBackupFilesDir/plingbuddy_events/`, iOS with `isExcludedFromBackup` on its directory. A device-to-device transfer can still copy it, so the anchor check below empties it, and the sender removes events stamped with another installation unsent (8).

The current Flutter SDK keeps its ids in `shared_preferences` and App Group `UserDefaults`, which are backed up, so a restore probably puts one device's ids on another phone. This design gives each device its own installation.

**Loading:**
- A missing file starts a new state.
- A file that can't be read yet (no permission, iOS protected data before the first unlock after a reboot, or Android credential-encrypted storage in direct boot, where the file looks missing) leaves the store unloaded. The brain sends nothing, never writes over it, keeps the `initialize` it couldn't run and the calls that change the state after it, and replays them in order on `protectedDataDidBecomeAvailableNotification` (iOS) or `ACTION_USER_UNLOCKED` (Android), or at the next `initialize`.
- A file that was read but can't be decoded, or has an unknown version, is renamed `<name>.corrupt`, reported, and a new state starts. The event queue is emptied first, stamped or not, as for another device's anchor (below): without a readable anchor, the device can't tell whether its unstamped events are its own.
- **Device anchor.** The state records the device it was made on: iOS `identifierForVendor`, Android `Settings.Secure.ANDROID_ID`. Both stay on the device and are never sent.
  - A different anchor on load means the file came over in a device-to-device transfer, which can copy even files excluded from backup. The device then starts a new installation, never accepted, that keeps its desired state, user included, so the user's recipient gets two devices instead of two phones sharing one. The event queue is emptied first, stamped or not: events queued before the first accepted `PUT` carry no installation, and would otherwise go out under the new one.
  - An anchor that can't be read yet (`identifierForVendor` can be nil until the first unlock after a reboot) isn't a mismatch: loading waits, as for an unreadable file.

### 4.2 Desired state

The brain doesn't think in requests. It keeps one record of what the backend should know, like a Django model instance you edit and then `save()` as a whole:
- `externalId`: `login` sets it, and so does `initialize` when given a non-null id; a null one keeps the stored user. `logout` clears it. It's persisted, so it survives a relaunch, and it's sent on every `PUT` (`null` when anonymous).
- **The recipient record**: everything the app set for the current user (email, country, language, time zone, notification preference, metadata keys, tags). Each entry has a *dirty* mark.
- **The device's locale** (when the locale switch is on): language, country and time zone, read again before every `PUT` and **sent on every `PUT`** for the fields the app hasn't set. They're read as today:
  - iOS: `Locale.preferredLanguages.first` (not `Locale.current`, which falls back to the app's development language), the region of `Locale.current` (`regionCode` on iOS 15), and `TimeZone.current.identifier`.
  - Android: the first entry of `LocaleList.getDefault()` as a language tag, its region, and `TimeZone.getDefault().id`.
  - A value the device can't detect is left out, never sent as `""`. The backend reads `""` as "clear this field", so a phone set to plain "English" with no region would otherwise wipe the stored country on every call.
- **Device properties**: the map the app set, **sent in full on every `PUT`** (the backend merges it).
- **Device facts**: push token, permission, app and OS versions, and the APNs environment. They're read again before every `PUT`, which is how permission granted in Settings is picked up, and sent in full every time.

**Rules for the record:**
- `setRecipientData`, `setTags` and `removeTags` update the record and **always** mark their keys dirty, even when the value is unchanged: another device of the same user may have changed it since.
- `initialize`'s `recipientData` marks only the keys whose value differs from the record, so an app that passes the same data at every launch sends it once.
- A `PUT` sends only dirty keys (a removed tag as `null`). When it's accepted, the marks on keys that haven't changed since the snapshot are cleared.
- **The whole record is marked dirty** when the backend's recipient may not have it: after `login` or `initialize` with an external id from anonymous (the backend may move the device to an existing recipient), after a 201 for an installation that was accepted before (the backend recreated it), and after a new installation (4.3).
- **The notification preference is removed on a login from anonymous**, sent or not, instead of being marked: a user who already exists keeps the preference the backend has for them, and the app sets it again after `login` if the device's choice should apply. `initialize` applies its external id before its recipient data, so a preference passed with the user in one `initialize` is kept.
- **The record is cleared** on a user switch and on `logout` from a signed-in user, because the data belongs to that user. A user switch is `login` **or `initialize`** with a non-null id different from the stored non-null one: apps sign users in through `initialize(externalId:)` too, so `initialize` follows exactly the same rules as `login`, or user Y's data would be sent to user X. `logout` while anonymous changes nothing.

**Clearing a field** follows the backend's `InstallationRecipientSerializer`:
- A field the app leaves out (null in the API) is unchanged.
- `""` clears `email`, `language`, `timezone` and `country`, and the SDK sends it as `""`. The SDK never sends `null` for `email`, `language`, `timezone` or `metadata`, which the backend refuses with a 400.
- Metadata keys can't be removed, because the backend merges them. A tag is removed with `removeTags`, sent as `null`.
- Clearing an app-set `language`, `country` or `timezone` while the locale switch is on gives the field back to the device: the next `PUT` sends the detected value, or leaves the field out when there is none. With the switch off it sends `""`.

**App data is checked when the app passes it in.** Lengths are counted in Unicode code points, as the backend counts them: Kotlin `codePointCount`, Swift `unicodeScalars.count`.
- Tags, by the backend's `clean_tags` rules: at most 100 with a value, keys of 1–64, string, number or boolean values, strings up to 255, no NUL, numbers within 15 digits either side of the point.
- Metadata and device properties: no NUL at any depth, no NaN or infinity.
- Email: a valid format.
- `country`: upper-cased, and exactly two letters. `language` is sent as given.
- The external id: 1–255, no NUL, no leading or trailing whitespace. The backend trims whitespace, so `" "` would arrive as a logout.

Invalid data is reported and never stored.

**A refused field never blocks the sync.** The backend checks the 100-tag limit after merging, and two devices of one user can each add 60, so not every 400 can be caught on the device. One `PUT` carries everything, so a refused field would otherwise block the token, permission and check-in for good.
- A 400 keyed by a field under `recipient` that the refused snapshot carried, or by `device_properties`: reported as the app's error naming the field. That field (or the device properties) is removed, and the engine sends again right away. Device properties that were already `{}` can't be removed, so when nothing else in the refusal changes the next request, the loop stops until the next `initialize`.
- A 400 under `recipient` that doesn't name a field the snapshot carried: reported naming every recipient field the snapshot carried as possibly wrong, then handled like any other 400 (below).
- A 400 keyed `external_id`: the external id reverts to the last accepted one. The login is refused, and the device never falls back to anonymous. When the refused user is the last accepted one, there's nothing to revert to, so when nothing else in the refusal changes the next request, the loop stops until the next `login`, `logout` or `initialize`.
- Any other 400 (`application_id` is a configuration error, everything else an SDK bug): reported, and the loop stops until the next `initialize`.

### 4.3 Sync engine

```
while desired state differs from what was accepted, or a check-in is due:
    snapshot = desired state with revision + 1       (persisted first; never send one that couldn't be)
    PUT it, retrying transient failures with the same revision
    2xx  → record it as accepted, clear the dirty marks it carried
           (201 for an installation accepted before: mark the whole record dirty and continue)
    409  → take the answered revision, continue (the next snapshot is + 1)
    400  → as in 4.2
    404  → as below
    401/403 with an identity error_code → Identity, below
    401/403 without one (a proxy or firewall) → access_denied, keep the token, catch up
    else → schedule the catch-up and stop
```

- **404** means the installation exists but the secret doesn't match: damaged state, or someone who read the id in a log created the row first with their own secret, which can happen even before this device's first `PUT` was accepted.
  - The engine starts a new installation, at most once per `initialize`, accepted before or not: a new id, secret and revision, never accepted and with no last accepted values (so the event senders wait for its first accepted `PUT`); the desired state is kept, the whole record is marked dirty, and queued events of the old id are removed.
  - A second 404 before the next `initialize` is a setup error: a wrong `baseUrl`, or a backend without the endpoint. It's reported and the loop stops until the next `initialize`. A wrong URL creates nothing on any server, so the bound only stops a local loop.
  - The bound lives in memory: every `initialize`, also a relaunch's, allows one new installation again, which removes the queued events of the one it replaces.
- **Calls made together become one request.** The loop starts after the calling thread's current turn, posted to the end of the main queue or main looper.
  - `initialize` applies, in this order: its configuration (resetting the state on a scope change), then `externalId`, `recipientData` and `deviceProperties`.
  - So a launch that knows its user sends one `PUT`, not an anonymous one followed by a move.
  - **Every API call returns as soon as its change is saved on the device**, never after the network call, and never suspends. The exception is `deleteRecipient`, whose outcome the app awaits; it too saves its change before it suspends, and a pending deletion goes before every other write. So calls made in one turn of the main thread become one request, also native `await initialize(...)` followed by `await login("X")`: neither suspends, so both changes are saved before the loop takes its snapshot. A Flutter `await` is a channel round trip, a turn of its own on the native side, so there the loop runs in between; the READMEs therefore tell apps to pass their user to `initialize`, which is one request everywhere. Merging is best effort for calls made from background threads.
- **The first `PUT` waits for the token** (up to the 15 s fetch timeout, as today) when permission is already granted, so the first call of an app whose devices were imported from another provider can claim its imported device (`installations-api.md`, section 3). The READMEs tell such apps to pass their user to `initialize`, so the claimed device doesn't pass through an anonymous recipient first.
- **Check-in**: once per app process, at its first foreground, the engine sends even if nothing changed, because the dashboard uses `last_seen_at` to tell which devices are in use.
  - Android: the process's first `ProcessLifecycleOwner` `ON_START`. Not `initialize`: FCM data messages start the process, and with it `Application.onCreate`, for every push.
  - iOS: `initialize`, unless `applicationState == .background`; otherwise the first `willEnterForegroundNotification`.
  - A background start still sends real changes. Later foregrounds read the device facts and locale again, and send only when they, the device properties, or a dirty key differ from what was accepted.
- **Deleting the recipient** goes before every other write while it's pending: a finishing `PUT` when the backend may hold the device on another user, then the delete, once the events round in flight got its answer. Afterwards the new anonymous installation waits for the next foreground, or for a change the app makes (`spec/api.md`, *Deleting the recipient*).
- **Catch-up**, as today:
  - a 429 waits `Retry-After`;
  - unreachable, a timeout or a 5xx waits 30 s, doubling up to 15 minutes;
  - one timer, and a success resets it;
  - the timers live in memory.
- **Identity**:
  - A `PUT` for a signed-in user uses the token from `login`, or asks the app's `identityTokenProvider`.
  - `identity_token_expired` or `_required` asks the provider once and retries. A provider that then has no token is a setup error at once, since sending without one would be refused again; one that fails (a throw or a timeout) is asked again by the catch-up.
  - A second refusal, or `identity_token_invalid` twice, is a setup error until the next `login`, `logout` or `initialize`. `identity_mismatch` is the app's error and isn't retried.
  - A switch from `Y` to `X` needs only `X`'s token, and a logout needs none.
  - The token lives in memory only and is never logged: it's a short-lived bearer credential for the user.
  - With identity verification on, the app must give a provider, because check-ins after a relaunch need a fresh token. The first `identity_token_required` without a provider is reported as a setup error.
- **Scope change** (another application id or backend URL): a new installation, a reset desired state, and the old scope's queued events removed.

### 4.4 Concurrency

The Dart brain relied on one event loop; native code has threads.
- **One write at a time, in order, across the HTTP call.**
  - Kotlin: writes run under one `Mutex` (`mutex.withLock`). It stays held across suspension points, so the second write waits for the first one's HTTP call, and it's fair, so writes run in call order. It isn't reentrant: code holding it never calls another locked operation. `limitedParallelism(1)` is not enough, because a coroutine suspended on the network frees the thread.
  - Swift: not an actor alone (actors are reentrant at every `await`), and not a serial `DispatchQueue` with completion handlers (the block ends before the request does). Each operation awaits the previous one's `Task<Void, Never>`, and the chain's tail is replaced under a lock. It's the same idea as Dart's `_queue` future chain.
- **State has its own short lock.** Record changes, snapshots and every state-file write run under one lock that never waits on the network (Kotlin `ReentrantLock` or `synchronized`, Swift `NSLock`, since `OSAllocatedUnfairLock` needs iOS 16 and the SDK supports iOS 15). The file is serialized and renamed while the lock is held, so two writes can't land out of order, which would lose dirty marks or roll the revision back. The write `Mutex`/task chain covers only the sync loop, so `login` or `setTags` never wait for an HTTP call.
- **The brain's operations take turns.** Every change to the state (`login`, `setTags` and the rest) the replay of calls deferred before the first unlock, and the end of a deletion with the replay of the calls held behind it run under one `operationLock` in `Brain` (Kotlin `ReentrantLock`, Swift `NSRecursiveLock`) that callers wait on. It's held only for local work, never across the network, and `initialize` marks the SDK initialized inside it, so a call from another thread either waits for the replay or queues behind it.
- **Readers in other components** (the iOS extension, the Android messaging service) see the old file or the new one, never a mix, because of the atomic rename. The file carries the installation for event sending only once it has been accepted; while a deletion of its recipient is pending, events are stamped with it but not sent.
- **One brain per app on Android.** `Application.onCreate` runs in every process of the app, so `initialize` is a no-op, logged once, unless the process name equals `context.applicationInfo.processName`. Use `Application.getProcessName()` on API 28+ and `ActivityManager.runningAppProcesses` by pid before.
- **The event queue** stays lock-free (one file per event, atomic rename), as documented in `spec/event-queue.md`.

### 4.5 Lifecycle and platform glue

- **Android**:
  - The messaging service, dismiss receiver and taps work from the persisted state, with or without `initialize` in this process.
  - **The permission prompt and the Settings dialog** are both shown by the SDK's transparent `PlingBuddyPermissionActivity`, declared with `android:exported="false"` and no intent filter.
    - It receives `onRequestPermissionsResult` itself, so neither apps nor wrappers forward anything.
    - It keeps a pending request across a rotation.
    - It never needs the app's current activity, which a late `initialize` (Flutter) wouldn't have seen.
  - **Taps**: `ActivityLifecycleCallbacks` registered by `initialize`, plus `PlingBuddy.handleIntent(context, intent)`, which wrappers call with the launch intent when their activity attaches and from `onNewIntent`. It skips `FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY` and an intent without the SDK's per-install tap key (the launch activity is exported, so any app can start it with a made-up id, but no app can read a `PendingIntent`'s extras), and removes the extras.
  - **`app_launched`** on the first `ProcessLifecycleOwner` start, **`app_resumed`** on each later one; the check-in only at the first (4.3).
- **iOS**:
  - No swizzling. The app or wrapper forwards the APNs registration callbacks.
  - The notification delegate keeps today's three-way sharing; its Flutter-specific part (`FlutterAppLifeCycleProvider`) moves into the plugin, which installs the SDK's delegate at launch through `installNotificationDelegate(leavingAlone:)`.
  - **`app_launched`** at the first foreground (`initialize` unless launched in the background, else the first `willEnterForegroundNotification`), **`app_resumed`** on each later `willEnterForegroundNotification`, never `didBecomeActive`.
- **One instance per process.** All Flutter engines share it, and there's no teardown. Android's has an internal `reset` for its own tests. iOS tests start at `Brain` instead: `PlingBuddy.initialize` touches `UNUserNotificationCenter.current()`, which crashes the Swift package's test host, as it has no app bundle.

## 5. Public API

`spec/api.md` holds the canonical API. Every SDK and the bridge use its names; only the calling style is idiomatic: Kotlin `suspend` plus callback overloads, Swift `async`, Dart `Future`.

| Operation | Meaning |
|---|---|
| `initialize(configuration, externalId?, recipientData?, deviceProperties?)` | Starts the SDK. `configuration`: `applicationId`, `baseUrl` (default production; a staging constant), `showNotificationsInForeground` (null = platform default: Android shows, iOS hides), `fetchLocaleAndTimezone`, `identityTokenProvider`. Calling it again applies new values. |
| `login(externalId, identityToken?)` | The signed-in user. |
| `logout()` | No user: a signed-in device moves to a new anonymous recipient. |
| `setRecipientData(...)`, `setNotificationPreference(preference)`, `setTags(map)`, `removeTags(keys)`, `setDeviceProperties(map)` | Checked locally, sent as changes (4.2). |
| `deleteRecipient() → deleted, pending or refused` | Erases the user's recipient on the backend (the right to erasure), then forgets the user on the device. Saved and sent before anything else; calls made meanwhile are held (`spec/api.md`, *Deleting the recipient*). |
| `askForPermission(settingsPrompt?) → Bool` | Prompts if it still can, or offers Settings. |
| `permissionStatus()` | `granted`, `provisional`, `denied` or `notDetermined`, without prompting. |
| `pushToken() → String?` | Only when notifications are allowed. |

- Before the first `initialize`, every other operation in the table reports `not_initialized` and answers its default, keeping nothing. The platform hooks, the extension helper and the native notification handling (showing, taps, dismissals, their events) aren't affected: they work from the persisted state, with or without `initialize` in this process.
- `spec/api.md` also names the production and staging URL constants.
- **Platform hooks** for wrappers and native apps: iOS `didRegisterForRemoteNotifications(deviceToken:)`, `didFailToRegisterForRemoteNotifications(error:)`, `handleWillPresent`, `handleDidReceive`, `installNotificationDelegate(leavingAlone:)` and `PlingBuddyNotificationService`; Android `PlingBuddyMessaging.handleMessage` and `PlingBuddy.handleIntent(context, intent)`.
- **Errors**: nothing throws. Errors go to the platform log (tag `plingbuddy`, `os_log`) and an optional error listener, which the bridge turns into `error` events. Reported errors never carry a credential: no URL, installation id, secret, push token or identity token. Platform errors, whose messages usually include the URL, are wrapped before they're reported.

**Flutter's API** takes the canonical names, a breaking change that costs nothing because no app ships the SDK yet:
- `init(...)` becomes `initialize(...)` and sends one `initialize` command. A null `externalId` keeps the stored user, as today.
- `fetchUserLocaleAndTimezone` becomes `fetchLocaleAndTimezone`, and `getToken` becomes `pushToken`. `SubscriptionData` is replaced by `deviceProperties`.
- New: `login`, `setRecipientData`, `setTags`, `removeTags`, `setDeviceProperties`, `permissionStatus`, and the identity token provider.
- Kept: `PlingBuddy.productionUrl` and `stagingUrl`, `logout` and `askForPermission`. `dispose()` only detaches the Dart listener.
- The constructor loses its HTTP parameters.

## 6. The bridge and future frameworks

Each native SDK ships a `Bridge`, like Airship's `airship-mobile-framework-proxy`:

```
handle(command, arguments: JSON object) → result: JSON value | error: code + message
events: (name, JSON payload)
```

- **JSON only**, so every framework can pass it: Flutter channels, React Native TurboModules, Capacitor, and Unity, which sends it as a string.
- **`spec/bridge.md`** lists every command, with its arguments, defaults, results and error codes: `initialize`, `login`, `logout`, `setRecipientData`, `setNotificationPreference`, `setTags`, `removeTags`, `setDeviceProperties`, `deleteRecipient`, `askForPermission`, `permissionStatus`, `pushToken` and `provideIdentityToken`. It also lists the events: `error` and `identityTokenRequested`. An unknown command answers `not_implemented`, and an unknown argument is ignored.
- **The bridge validates and applies defaults**, so wrappers don't repeat the rules.
- **Callbacks** are an event plus a reply command: `identityTokenRequested {requestId, externalId}`, answered by `provideIdentityToken {requestId, token|null}`, or `{requestId, failed: true}` when the app's provider threw, within 10 s. A failure or no reply in time counts as a provider failure, which the catch-up asks again; only a null token counts as no token.
- **Event buffering**: events raised before a listener attaches are kept and delivered on attach, at most 50, oldest dropped. The buffer exists only once a wrapper has created the bridge.
  - `identityTokenRequested` isn't in that buffer, so `error` events can't push it out. There's at most one open request (one write at a time); it's kept apart and delivered on attach while its 10 s run, and dropped when they're over.

**Adding a framework:**
1. Forward the commands and events.
2. Forward the platform hooks the framework owns: iOS app-delegate callbacks, `installNotificationDelegate(leavingAlone:)` at launch, and the notification delegate if it claims it; Android `PlingBuddy.handleIntent`.
3. Write the API in the framework's idiom, mapping onto `spec/api.md`.
4. Test the translation with one parametrized test over the command table.
5. Write a README and an example, and add CI.

## 7. Flutter as a translation layer

- **`flutter/lib`**: the public API, its types and forwarding over one method channel. It holds no state, does no HTTP and runs no timers.
  - On a platform without a native SDK (web, desktop), every call reports a `PlingBuddyError` with the code `unsupported_platform` (`spec/api.md`) through `FlutterError.reportError` and answers its default.
  - The `http`, `shared_preferences` and `package_info_plus` dependencies go if nothing else needs them.
- **`flutter/android` and `flutter/ios`**: the channels to the bridge, the platform hooks, and the Flutter-specific delegate logic.
- **Tests**: translation only (6, step 4). Today's Dart tests are the behaviour spec: every rule they assert that survives becomes a conformance scenario or a native test before they're deleted. `docs/internal/design/dart-test-mapping.md` (written in phase 1) says where each one went; phase 3 checks it and deletes it.
- **Wiring during development.** A podspec can't depend on a path and a plugin's Gradle file can't include a project, so the host app wires the SDKs in:
  - **Android**: `flutter/example/android/settings.gradle.kts` does `includeBuild("../../../android")`, and the plugin depends on `com.plingbuddy:plingbuddy-android`. Composite builds substitute by `group` and project name, so the module is `:plingbuddy-android` with `group = "com.plingbuddy"`. `android/` pins the same Android Gradle Plugin and Kotlin versions as the example. A build needs `ANDROID_HOME` or a gitignored `android/local.properties`.
  - **CocoaPods**: the plugin podspec has `s.dependency 'PlingBuddySDK'`, and the example's Podfile adds `pod 'PlingBuddySDK'` and `pod 'PlingBuddyExtension'` with `:path => '../../../ios'` (the extension pod in the `NotificationService` block too).
  - **The plugin is CocoaPods-only until the release project.** A local package's identity is its folder name, which differs per worktree, and Flutter reaches plugins through symlinks, so SPM can't be wired during development. Phase 3 removes `flutter/ios/plingbuddy/Package.swift` and says so in `flutter/README.md` (its "works with both CocoaPods and Swift Package Manager" line and the SPM extension steps), `flutter/CHANGELOG.md` and `flutter/CLAUDE.md`. The release project brings SPM back, with the root package by URL.
  - The native iOS example uses CocoaPods with `:path => '..'`, and the root package is built and tested on its own (8).

## 8. Behaviour and tests

**Carried over from `flutter/CLAUDE.md`** (as conformance scenarios where it's brain behaviour):
- Never throws.
- One write at a time; catch-up and backoff; in-memory timers; timeouts and in-call retries, which now apply to every write, since every write is idempotent.
- Rate-limit budgets and `Retry-After` parsing (whole seconds, default 60 s, kept within 1 s–1 h).
- Scope and its reset; the base URL's trailing slash and relative paths.
- Platform names; fields cut to 255 code points; the short OS version; the APNs environment mapping (`development` → `sandbox`, anything else → `production`).
- The event queue format, caps and expiry; native one-shot sends.
- The retrying event sender:
  - batches of 100, notifications first;
  - a 400 drops the batch;
  - other errors keep the batch and stop that endpoint for the round;
  - a 429 keeps the events and sends again after `Retry-After`, with one timer;
  - one round at a time, and a request during a round gives exactly one more round;
  - a round runs after every write (also failed ones), after a permission request, after a resume and after the catch-up;
  - events wait for the first accepted `PUT`, and events of another scope, or stamped with another installation (a replaced one, or another device's after a transfer), are removed unsent.
- Device events: `app_launched`/`app_resumed`, permission changes (with Android's was-enabled marker) and `token_refreshed`.
- All of Android's notification display, channel, image loading, seen ids, taps and dismissals, and all of iOS's delegate sharing, extension helper, delivered-notification reconcile and reported ids.
- Permission flows, Settings dialogs, token timeouts and coalescing, and the permission marker files.
- The privacy manifests and the Play Data safety table, with two changes. The installation id is added (`DeviceID`; *Device or other IDs*). The `UserDefaults` required-reason entry is removed, because the state is a file now. The secret is a credential, not user data, and the device anchor never leaves the device, so neither is declared.

**Changed**:
- Subscription uuids become the installation id and secret, and nothing is backed up.
- `shareState` goes: the extension and the messaging service read the state file.
- Dart's `EventService` and `DeviceEventRecorder` move to native.
- `usableLocaleAndTimezone` isn't ported, because the backend now ignores unknown values. Blank detected values are still left out (4.2).
- The check-in happens once per process at its first foreground.
- Recipient data is sent as changes.
- `logout()` while anonymous does nothing.
- The Android permission UI runs in the SDK's own activity.
- The extension pod becomes `PlingBuddyExtension`, and its helper class `PlingBuddyNotificationService`.

**Dropped** with the old API:
- recipient and subscription uuids and the register/update split;
- classifying requests as idempotent or not;
- stale-id recovery;
- identify-or-move (`flutter/CLAUDE.md`'s `claimRecipient`) and the pending logout;
- the trade-offs about non-idempotent registers and about sharing state from `_enqueue`.

**Where tests run**, without Flutter:
- Android: `./gradlew :plingbuddy-android:testDebugUnitTest` in `android/` (Robolectric).
- iOS: `xcodebuild test -scheme PlingBuddySDK-Package -destination 'platform=iOS Simulator,name=<iPhone>'` at the repo root.
- The Flutter example's `RunnerTests` and the plugin's Kotlin tests cover only translation code.

**Conformance suite** (`spec/conformance/*.json`):
- **Format**: `given` (stored state, configuration, platform facts, scripted backend answers), `when` (API calls, lifecycle events, clock advances) and `then` (the requests in order with their bodies, the stored state, the reported errors).
- **Runners**: each SDK's test target runs the files against its real brain with fakes for the backend, the clock and the platform. The build passes the directory: on Android a `systemProperty` plus `inputs.dir`, so a changed scenario reruns; on iOS via `#filePath`. Both fail when they find no scenario files, or a file without scenarios.
- A scenario that passes on one platform and fails on the other is a bug, never a reason to fork it.
- **Scenarios to include:**
  - **The anonymous path**: one `PUT` with `external_id` null; `setTags` then `logout()` still sends the tags; `login` from anonymous resends the record; a relaunch keeps the installation.
  - `initialize` with a user and data while another user is stored: one `PUT` with the new user's data, and none of the old user's.
  - `initialize(...)` then `login(...)` in one turn of the main thread: one `PUT`.
  - A device with no detectable region sends no `country`.
  - A slow write while `login` is called.
  - The same `recipientData` again isn't sent; an explicit `setTags` with an unchanged value is; an app-set country beats the device's region.
  - A dropped field, a refused external id that keeps the user, and any other 400 stopping the loop.
  - A `409` resending with the answered revision + 1; a `201` for a known installation resending the record.
  - A `404`, on an accepted installation and on a first `PUT`, starting one new installation; a second `404` before the next `initialize` stopping the loop; the next `initialize`, also in a later run, allowing one new installation again.
  - A background start sends no check-in.
  - Emoji in tags (counting code points).
  - No reported error contains the installation id or secret.

**Native tests** for what scenarios can't reach:
- notification display, the delegate and the extension;
- the permission activity, including that it isn't exported;
- the secret's encoding over many secrets (`^[A-Za-z0-9_-]{43}$`);
- the state file: the App Group move, an unreadable file that's left alone, a corrupt one set aside with the queue emptied, and a file with another device's anchor starting a new installation that keeps the user and empties the queue (both with one stamped and one unstamped event);
- the event queue files, and that their directory is excluded from backup;
- the main-process check.

**Bridge tests**: every command and event in `spec/bridge.md`.

**End-to-end** (the agent, in phase 5): the example apps on a simulator and an emulator against a local backend serving the installations API. The Django admin should show the installation, its recipient and its events. Real pushes need real devices: that's left to the user.

## 9. How the work is done

### 9.1 One agent, a living doc

- **One agent does the work**: Claude Code in this repo, phase by phase, over as many sessions as it takes. This is **not a multi-agent, one-shot run**. There are no parallel implementation agents, and the work happens in one checkout of one branch. The only other agents are read-only exploration subagents (Sonnet, under the user's rules) and the reviewers `/ultra-reviewer` starts.
- **This doc is the guideline, and a living doc.** The agent works from it, and it's the memory between sessions: a new session reads it and carries on from Progress (section 12).
- **When something turns out differently** from what this doc says (a better design, a wrong assumption, the backend's actual contract, a platform that behaves otherwise), the agent stops and proposes the change to the user. Once the user agrees, it updates this doc in its own commit (`docs: ...`) before going on. The doc and the code never drift apart silently.
- `installations-api.md` is the backend's design, in the backend repo. It's implemented, and from then on the backend's `SDK_CHANGELOG.md` and `/sdk/v1/schema/` win over it. Changes to the contract go through the user and the backend session. Two lines there are known to be out of date and aren't a reason to stop: §2's Keychain storage, where 4.1 wins, and the status paragraph's "keeps a copy of this file next to it", since this repo no longer has one. The user passes both corrections to the backend session.

### 9.2 Approval and branches

- **This doc is on `main`** (PR #25), and `installations-api.md` is on the backend's `main`. That, and the doc fixes after it, say the user wants the plan carried out; phase 0 confirms the specific permissions.
- The agent works on the branch the user checked out for it (`replace-flutter-engine-with-native-engine-ghipj`, off `main`), phase after phase, with one commit per part.
- **Every commit leaves the branch working**: Flutter, and every native SDK built so far, build and pass their tests.
- **The end is one pull request to `main`,** so the required checks and CodeRabbit run on it. Nothing is pushed without the user's go.
  1. Phase 6: the agent reports to the user (section 10) and waits.
  2. Fixes from the user's comments go on the branch in new commits.
  3. On the user's go, in this order:
     1. the checks of 9.4 run on the branch;
     2. phase 6's tick and the Status line "done" go in one commit;
     3. on the user's explicit go to push, the agent pushes the branch (outside the sandbox) and opens the pull request with `gh pr create`. The user merges it.

  If a check fails, stop and ask.
- **Progress ticks** (`docs: tick phase <n>`) carry the hash of the phase's last commit. Phase 6's carries none; the agent gives the pull request's link after opening it.

### 9.3 Phases

| Phase | Work |
|---|---|
| 0 | Preconditions and the user's go (below). |
| 1 | `spec/`: `api.md`, `bridge.md`, `event-queue.md`, the conformance format and scenarios, derived from section 8, today's Dart tests and `installations-api.md`. |
| 2a | The Android SDK in `android/` (below). |
| 2b | The iOS SDK in `ios/` and the root `Package.swift` (below). |
| 3 | Flutter becomes the translation layer (below). |
| 4 | CI and the remaining docs (below). |
| 5 | `/ultra-reviewer` over the branch against `main`, with this doc and `installations-api.md` passed as guideline files (the latter as a scratchpad copy, read as in phase 0), and fixes in new commits. Then the conformance runs and the end-to-end check (8). The root `CLAUDE.md` contract table is checked against the backend's `SDK_CHANGELOG.md` and `/sdk/v1/schema/`. |
| 6 | The report (section 10), the user's review, and the pull request on the user's go (9.2). |

The phases run one after the other.

**At the end of phases 1 to 4**, the agent may run one `/ultra-reviewer` round on that phase's commits and fix only real errors: one round, never a loop. Phase 5 is the full review of the whole branch.

**Phase 0**:
- **Preconditions**:
  - This doc is committed (`git ls-files --error-unmatch docs/internal/design/native-brain.md` succeeds, and `git status --porcelain -- docs/internal/design` is empty).
  - `installations-api.md` and `SDK_CHANGELOG.md` are read from the backend's `main`, not whatever the backend checkout has checked out: `git -C <backend checkout> fetch`, then `git -C <backend checkout> show origin/main:<file>`. The fetch needs its allow rule (**Permissions** below), so in phase 0 this check runs once the user says the rules are in. Every later phase reads them the same way.
  - If either check fails, stop and ask; the user can paste the file from GitHub.
  - Toolchains: JDK 17 or 21, Xcode, CocoaPods, Flutter 3.41.x, the Android SDK location, Docker (for `act`) and `actionlint`.
- **One question round** (AskUserQuestion). Proceed only on a yes:
  - the `docs: tick phase <n>` commits of 9.2 (the push and the pull request wait for a separate go at the end);
  - creating `android/CLAUDE.md` and `ios/CLAUDE.md`, with the accepted trade-offs of section 11;
  - for the end-to-end check: the user runs the local backend (`docker compose up` in the backend checkout) and gives an application id and an admin login, or allows `Bash(docker:*)` so the agent can start it;
  - anything else the agent wants confirmed.
- **Permissions.** The build commands (section 10) run outside the sandbox, and an answer to a question doesn't grant that. The user adds the allow rules below, with matching sandbox exclusions, to their own gitignored `.claude/settings.local.json`, and the agent waits until they say it's done. The agent never edits settings files.
  - `Bash(flutter:*)`
  - `Bash(./gradlew:*)`
  - `Bash(xcodebuild:*)`
  - `Bash(xcrun simctl:*)`
  - `Bash(pod:*)`
  - `Bash(act:*)`
  - `Bash(docker:*)`, when the user lets the agent run the backend for the end-to-end check
  - `Bash(git -C <backend checkout> fetch)`, with the path exactly as the agent runs it and without `:*`: a prefix rule would also allow any fetch arguments outside the sandbox.

**Phase 2a, Android:**
- **Copy** today's native code from `flutter/android` (don't move it).
- Build the brain (section 4), its tests and the conformance runner, the bridge, a minimal example app, `android/CLAUDE.md` and the README.
- Add the Gradle `.gitignore` rules, including `local.properties`.
- The example applies `com.google.gms.google-services` only when its `google-services.json` exists, as the Flutter example does. Otherwise CI and fresh clones fail to configure.

**Phase 2b, iOS:**
- The same for iOS: copy today's code, with the extension module as its own product, the SDK's test target, a native example on CocoaPods, and `ios/CLAUDE.md`.
- It checks the root package with `xcodebuild build` of `PlingBuddySDK`, and of `PlingBuddyExtension` with `APPLICATION_EXTENSION_API_ONLY=YES`, destination `generic/platform=iOS Simulator`. It also runs the tests (8).
- Add the Xcode and SPM `.gitignore` rules (`DerivedData/`, `xcuserdata`, `.build/`, `.swiftpm/`), also to the root `.gitignore`.

**Phase 3, Flutter:**
- Wire the plugin and the Flutter example to the native SDKs (section 7), and in the same part delete `flutter/android`'s and `flutter/ios`'s old native code and the Dart brain.
- Replace the Dart tests with translation tests, after checking `docs/internal/design/dart-test-mapping.md` and adding what it says is missing; the same part deletes that file. Update the example and the README.
- The README keeps its Privacy section and Data safety table, with the installation id added and the `UserDefaults` entry removed (section 8), and names `android/README.md` and the `ios/` manifests as their source.
- The plugin becomes CocoaPods-only (section 7).
- Rewrite `flutter/CLAUDE.md` and the root `CLAUDE.md`'s layout paragraph (below).

**Parts inside a phase**: split by layer, foundation first, one commit per part, and every part builds and passes its tests (the user's rule). For 2a, for example:
1. copy the code;
2. `StateStore`, `BackendClient`, `SyncEngine` and the conformance runner;
3. the bridge;
4. the platform glue;
5. the example, README and CLAUDE.md.

**Why copy, then delete in phase 3.** Until phase 3, Flutter keeps running on its own untouched native code, so it stays green without any effort. Wiring the plugin to the SDKs earlier would put two FCM services in one app, and the extension would read a state file the old plugin doesn't write. The history of the copied files is found with `git log --follow -C --find-copies-harder`, which the Android and iOS rules in `.claude/rules/` say.

**A scenario that turns out wrong** is fixed in `spec/` in its own commit. If the fix changes behaviour this doc describes, it goes through the living-doc rule (9.1) first.

**CLAUDE.md files**:
- **Phases 2a and 2b**: `android/CLAUDE.md` and `ios/CLAUDE.md` describe the new brain and *copy* the matching parts of `flutter/CLAUDE.md`:
  - notifications, the delegate's three-way sharing, the extension, CocoaPods, privacy, commands and testing patterns;
  - the accepted trade-offs of the copied code: the Kotlin `TAG` per file, the lock-free queue, native senders ignoring `Retry-After`, in-memory timers;
  - the tooling rules: JDK, Gradle wrapper hash and SDK location for Android; the sandbox and the `xcodeproj` gem for iOS.

  The event queue format lives only in `spec/event-queue.md`. When copying, the old "claim" (an anonymous recipient taking an external id, `claimRecipient`) becomes "identify": "claim" now means only an import taken over by its push token.
- **Phase 3**: `flutter/CLAUDE.md` loses what was copied. It keeps:
  - the example's tooling, run commands and setup notes;
  - the Flutter delegate notes (`FlutterAppLifeCycleProvider`, and `firebase_messaging` with the AppDelegate setup);
  - the Flutter-only trade-offs: the Swift `args` local, the example's old ids, and the `firebase_messaging` limitation.

  The docs rule (apps leave out `baseUrl` for production and use the staging constant) moves into the root `CLAUDE.md`, next to the rule that PlingBuddy is hosted by Zaur Labs.

**Phase 4**:
- **CI** keeps the root `CLAUDE.md` design: no `paths` filters, because Flutter, Android and iOS are required checks and a workflow skipped by a filter never reports them.
  - The `Changes` job's pathspec widens to `android/`, `ios/`, `flutter/` and `Package.swift` with Markdown excluded, plus `spec/` with its Markdown, and the workflow file.
  - The job names stay **Flutter**, **Android** and **iOS**, so the "Require checks" ruleset doesn't change. The Android job runs `android/`'s tests and the plugin's. The iOS job runs the SDK's tests, the two root-package builds, and the CocoaPods build and `RunnerTests` through the Flutter example.
  - The Flutter steps keep the workflow's `flutter` working directory; the native SDK steps set their own (`android/`, or the repository root for the Swift package).
  - It keeps the other root `CLAUDE.md` conventions: the triggers (pull requests to `main`, pushes to `main`, `workflow_dispatch`), the concurrency groups (cancel PR runs, never `main` runs), the `FLUTTER_VERSION` pin, SHA-pinned actions with version comments, `persist-credentials: false`, `contents: read`, and `timeout-minutes`.
  - It's checked with `actionlint`, and the Flutter and Android jobs with `act`, with the main checkout's `.actrc` settings passed as flags.
- **Docs**:
  - the root `CLAUDE.md` CI section, and its contract table, written from the backend's changelog and schema;
  - the root `README.md`, the SDK READMEs, and `flutter/CHANGELOG.md`; the native SDKs start their own changelogs;
  - the accepted trade-offs of section 11 in the native `CLAUDE.md` files.
- The repo's own `review-branch` skill was deleted on 2026-10-27, so `/ultra-reviewer` is the review.

### 9.4 Definition of done

- After the user's go, a pull request to `main` holds the native SDKs, the thin Flutter plugin, `spec/` and CI, and its required checks pass. The Dart brain and Flutter's old native code are gone.
- Every CI command passes locally:
  - `flutter analyze` and the Flutter tests;
  - `android/`'s tests and the plugin's;
  - the iOS SDK's tests, the two root-package builds, and the CocoaPods build and `RunnerTests` through the Flutter example;
  - both conformance runs, passing the same scenario set;
  - `actionlint`, and `act` for the Flutter and Android jobs. The iOS job first runs on GitHub, on the pull request.
- The example apps register against a local backend.
- The READMEs, CLAUDE.md files and changelogs describe the new layout.
- Progress and the Status line are up to date.

## 10. The agent's rules

These come from the user's global instructions, and the agent follows them throughout.

- **Commits**:
  - One part per commit, made when its tests pass.
  - One lowercase subject line `<type>: <comment>`, with the types `feat`, `bug`, `chore`, `refactor`, `docs`, `test`, `style` and `perf` (`bug`, never `fix`).
  - No body, no trailers, **no `Co-Authored-By` or any AI attribution**, the user's git identity.
  - Tick commits use the same form, with `-m`, and only after phase 0's yes.
  - Never amend, squash, rebase or force. Push only once, at the end, on the user's explicit go.
- **Naming**: full words, no single letters or cryptic abbreviations, no shadowed built-ins, platform conventions followed.
- **Comments**: only where the code needs a why. Docstrings on public API.
- **Tests**: business behaviour, mocked only at the boundaries, one test per rule with parametrized cases. A bug fix, including a review fix, adds a test that reproduces it.
- **CLAUDE.md upkeep**: each part fixes the CLAUDE.md sections it makes wrong, by editing them. The exception: `flutter/CLAUDE.md` and the root `CLAUDE.md`'s layout are rewritten in phase 3, when the Flutter code changes.
- **User-facing docs**: PlingBuddy is a service hosted by Zaur Labs; app owners create their account and applications in its dashboard and find the application id there, and never run the service. Production is the default `baseUrl`, and staging uses the constant.
- **The sandbox**: `flutter`, `xcodebuild`, `xcrun simctl`, `./gradlew` and `pod` write outside the project and download dependencies, `act` (and `docker`) need the Docker socket, and `git -C <backend checkout> fetch` and `git push` use SSH to GitHub, which the sandbox's proxy refuses, so all of them run outside it, on the user's allow rules (the push on the user's go). Never edit settings files or work around a refused command; tell the user instead.
- **Reviews**: one `/ultra-reviewer` round at the end of phases 1 to 4 at most, and the full `/ultra-reviewer` in phase 5. Never a loop.
- **Stop and ask**, with every question in one round, when:
  - the backend differs from `installations-api.md` in a way that matters;
  - something needs a change outside this repository;
  - a decision here turns out wrong, impossible or worse than an alternative (the living-doc rule, 9.1);
  - a destructive git operation looks needed;
  - **anything comes up that these docs don't answer.** What they decide is decided, and what they don't decide isn't.
- **The final report**:
  - Explain the why, with Django analogies; the user has little Kotlin, Swift or Dart experience. Quiz them on behaviour.
  - Name each concurrency mechanism and the race it prevents.
  - Walk through the security choices (the secret, identity tokens, errors without credentials).
  - List the tested behaviours, one line each.
  - Show `/ultra-reviewer`'s numbered report, rejected findings included.
  - Deliberate choices a reviewer flags go into accepted trade-offs only after the user confirms them.

## 11. Trade-offs and risks

**Accepted trade-offs** (confirmed in phase 0, written into the native CLAUDE.md files in phase 4):
- The identity token is in memory only, so a relaunch needs the provider.
- A refused app field is dropped and only reported.
- The device can't check the tag limit across devices.
- There's no rotation of the installation id and secret.
- A leaked installation id can confirm that the installation exists.
- The app is the authority on the user: an import that sets a user on an SDK device lasts until the device's next call, unless the app logs that user in.
- A push token names the device: any installation sending a known token takes it from the row holding it, a live installation included, and that device gets no campaigns until its next check-in takes it back.
- A push token claims an unclaimed import's device row and history once (first come, first served), never its user. An import is only claimed by an installation's first call.
- An app with imported devices that doesn't pass its user to `initialize` moves its claimed device through a new anonymous recipient once.
- A removed App Group starts a new installation.

**Risks**:
- **The two brains drifting**: reviews read the Kotlin and Swift modules side by side.
- **Threading breaking one-write-at-a-time**: guarded by the overlap scenarios.
- **The extension's memory**: it links only `PlingBuddyExtension`.
- **Unpublished native SDKs**: the plugin only works inside this repo until the release project publishes them (Maven Central, CocoaPods trunk, an SPM tag) and switches the plugin to versions.
- **The backend's result differing in details**: checked in phases 0, 4 and 5.

**Later projects**: publishing; React Native as the next framework; deep-link handlers exposed through bridge events; rotating the installation id and secret; KMP, if the brain grows a lot.

## 12. Progress

- [x] Phase 0: preconditions and the user's go (e9f874b)
- [x] Phase 1: `spec/` written (af16cfc)
- [x] Phase 2a: Android SDK (c8101f2)
- [x] Phase 2b: iOS SDK (4e51d04)
- [x] Phase 3: Flutter translation layer (fc72a5c)
- [x] Phase 4: CI and docs (ec9d80e)
- [x] Phase 5: review and end-to-end check (e3c884b)
- [x] Phase 6: pull request to `main` opened
