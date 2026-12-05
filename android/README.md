# PlingBuddy Android SDK

Registers an Android app's devices with PlingBuddy, the notification service hosted by Zaur Labs, keeps them in sync, and shows the service's push notifications. App owners don't run the service: they get an application id from Zaur Labs.

The SDK is written in Kotlin and has no framework dependency. Framework SDKs (the Flutter plugin in `../flutter`) are built on top of it.

## Install

The SDK isn't published yet. Inside this repository, an app depends on the `:plingbuddy-android` module, as the example in `example/` does. A build elsewhere includes this directory as a composite build and depends on `dk.zaur:plingbuddy-android`:

```kotlin
// settings.gradle.kts
includeBuild("path/to/plingbuddy-sdks/android")

// app/build.gradle.kts
dependencies {
    implementation("dk.zaur:plingbuddy-android")
}
```

It needs Android 7.0 (API 24) or later.

## Firebase

1. Create a Firebase project, register your Android app in it and download `google-services.json` into your app module.
2. Apply the Google services Gradle plugin, `com.google.gms.google-services`, to the app module.

Without Firebase set up, the SDK still runs, but never gets a push token. The SDK's manifest declares `INTERNET` and `POST_NOTIFICATIONS`, so the app needs no permission entries of its own.

## Usage

Start the SDK in your `Application`'s `onCreate`, so it also runs when a push starts the app's process:

```kotlin
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        PlingBuddy.initialize(this, Configuration(applicationId = "<your application id>"))
    }
}
```

- Leave out `baseUrl` for the production service. For staging, pass `baseUrl = PlingBuddy.STAGING_URL`.
- `initialize` can be called again; each call replaces the whole configuration, so pass every setting again, `baseUrl` included. A configuration without it goes to production, which starts a new installation there.
- Every call returns as soon as its change is saved on the device, except `deleteRecipient`, which answers how its first attempt ended, and calls made while a deletion is pending, which wait in memory until it ends ([Deleting the user](#deleting-the-user)). The SDK sends it itself, combines changes made together into one request, and sends again later when the service can't be reached.
- `initialize` only does something in the app's main process; in any other process it's ignored.

Then ask for permission when the app wants to offer notifications:

```kotlin
lifecycleScope.launch {
    val allowed = PlingBuddy.askForPermission()
}
```

`askForPermission` shows the system prompt while Android still allows it, and once it doesn't (the user denied it), a dialog offering the app's notification settings. Its texts can be changed with a `SettingsPrompt`. It answers whether notifications are allowed afterwards. Java and other callers without coroutines use the overload with a callback. `PlingBuddy.permissionStatus()` reads the permission without prompting, and `PlingBuddy.pushToken()` answers the FCM token while notifications are allowed.

On Android 13+, the system prompt only appears for apps that target API 33 or higher. For apps that target lower, Android shows its own prompt when the app creates its first notification channel; `askForPermission` then shows the Settings dialog instead.

### Users

The SDK works without users: a device without one belongs to an anonymous recipient.

```kotlin
PlingBuddy.login("user-42")   // the user signed in
PlingBuddy.logout()           // the user signed out
```

- `login` with another user moves the device to that user's recipient. Logging out moves it to a new anonymous recipient.
- When the app knows its user at launch, pass it to `initialize(..., externalId = "user-42")`, so the first request already names the user.
- The SDK remembers the user, so `initialize` without an `externalId` keeps it.
- If the application has identity verification turned on, give `Configuration` an `identityTokenProvider` that gets a token for the user from your own backend. You can also pass one to `login`. Tokens are kept in memory only.
  - Throw when you can't get a token right now, for example while your backend is unreachable: the SDK asks again later.
  - Return null only when there's no token for this user. After the service refused a request for identity, that stops the sync until the next `login`, `logout` or `initialize`.

### Recipient data, tags and device properties

```kotlin
PlingBuddy.setRecipientData(RecipientData(email = "a@example.com", country = "DK"))
PlingBuddy.setTags(mapOf("plan" to "pro", "level" to 3, "beta" to true))
PlingBuddy.removeTags(listOf("beta"))
PlingBuddy.setDeviceProperties(mapOf("model" to Build.MODEL))
```

- A text field (`email`, `country`, `language`, `timezone`) left null is unchanged, and an empty string clears it.
- `metadata`, tags and device properties are merged into what the service has, so a key that's left out isn't removed; remove a tag with `removeTags`.
- With `Configuration(fetchLocaleAndTimezone = true)`, the device's language, region and time zone fill in the fields the app hasn't set.
- Data is checked when it's passed in: at most 100 tags, keys of 1 to 64 characters, text values of at most 255 characters, a valid email, a two-letter country. Invalid data is reported and not stored.

### Notification preference

Users can choose in your app whether they want all notifications or only the required ones (receipts, security alerts and the like). Campaigns are marked required or promotional in the dashboard, and a promotional campaign leaves out every user who chose required only.

```kotlin
PlingBuddy.setNotificationPreference(NotificationPreference.REQUIRED)
```

- It belongs to the user, like tags: when they're signed in on several devices, the last choice sent from any of them applies. A user the service was never told about gets all notifications.
- `RecipientData(notificationPreference = ...)` sets it too, also through `initialize`. But a preference passed to `initialize` is your choice for whoever is signed in at that launch, so it's sent again for the signed-in user at the next `initialize` after a login.
- Signing in from anonymous doesn't send the device's choice, so a user who already exists keeps theirs. To apply the choice made before signing in, call `setNotificationPreference` again after `login`.
- The SDK doesn't read the preference back from the service, so keep the value your settings screen shows yourself.

### Deleting the user

For your app's "delete my account" (GDPR's right to erasure, App Store guideline 5.1.1(v)), `deleteRecipient` erases the current user's recipient on the service: every device of theirs (this one and the others), the notifications sent to them and every event about them. It can't be undone.

```kotlin
when (PlingBuddy.deleteRecipient()) {
    DeletionOutcome.DELETED -> showAccountDeleted()
    DeletionOutcome.PENDING -> showDeletionPending()
    DeletionOutcome.REFUSED -> showDeletionFailed()
}
```

- It answers how the first attempt ended: `deleted` (the device then forgets the user and their data, and is anonymous), `pending` (it couldn't be sent yet, for example offline; the SDK keeps trying, also after a relaunch) or `refused` (the service won't delete it, or the device couldn't save the request; the user and their data stay as they were, the calls made meanwhile are applied, and the reported error says why).
- `pending` doesn't promise the deletion will go through: a later attempt can still be refused, for example with `identity_verification_required`, and that's reported to the error listener. Show the user that the deletion is pending, not that it's done.
- Before the device's first unlock after a restart, the SDK can't read its state yet: the call then answers `pending` and waits in memory until the unlock, so a restart before it loses the request.
- **A signed-in user can only be deleted when the application verifies identities**, since otherwise anyone who knows the external id could erase that user. Without it, the answer is `refused` with `identity_verification_required`, and your backend has to erase the user another way. An anonymous user can always be deleted.
- Calls made while the deletion is pending wait for it in memory and are applied after it. They aren't saved, so a relaunch before the deletion ends loses them; pass your user and data to `initialize` at every launch, as usual.
- The user's other devices aren't told: they register again with their next update, still signed in if your app keeps them so. Sign the user out there yourself.
- Erasing the user in your own backend is up to you; the SDK only erases what PlingBuddy holds.

### Errors

Nothing throws. Errors go to the log under the tag `plingbuddy`, and to a listener:

```kotlin
PlingBuddy.setErrorListener { error -> Log.w("app", "${error.code}: ${error.message}") }
```

An error with `transient = true` (offline, rate limited, a server error) passes by itself; the SDK sends again. Errors never contain the device's credentials or push token.

## Notifications

The service sends Android data messages, which Android doesn't show by itself. The SDK's messaging service shows them, also while the app is in the background or not running.

- **Duplicates:** a copy of a notification the device already received isn't shown again, even if the user dismissed the first.
- **Turned off:** nothing is shown while notifications, or the SDK's channel, are turned off for the app.
- **In the foreground:** shown, unless the configuration says `showNotificationsInForeground = false`.
- **Pictures:** downloaded over https only, at most 5 MB and within 5 seconds; otherwise the notification is shown without one.
- **Tapping** opens the app's launch activity, with the notification's id in the `dk.zaur.plingbuddy.notification_id` extra. The SDK reports the tap when an activity is created with that intent. A running app gets the tap in `onNewIntent` instead; call `PlingBuddy.handleIntent(this, intent)` there.
- **Only the service's messages** are shown: those whose `data` has a `notification_id`. Other senders' messages are left to the app.

### Channel, icon and colour

The SDK posts to one channel, `plingbuddy_default`, named "Notifications" (translated to Danish, Swedish, Norwegian, Finnish and German), with high importance. It's created once the user allows notifications through `askForPermission`, or else with the first notification.

Override these resources by name in your app:
- `string/plingbuddy_channel_name` for the channel name;
- `color/plingbuddy_color` for the accent colour (transparent by default: none);
- `drawable/plingbuddy_ic_notification` for the small icon. It must be white on transparent, because Android draws only its shape.

### Your own messaging service

Android delivers FCM messages to one messaging service per app. If your app has its own, remove the SDK's and pass messages on from yours:

```kotlin
class AppMessagingService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        if (!PlingBuddyMessaging.handleMessage(this, message)) {
            // Not PlingBuddy's message: handle it yourself.
        }
    }
}
```

```xml
<service
    android:name="dk.zaur.plingbuddy.sdk.PlingBuddyMessagingService"
    tools:node="remove" />
```

`handleMessage` blocks while a picture loads, so call it from `onMessageReceived` or another background thread.

## Events

The SDK tells the service what happens to its notifications and to the device, so the dashboard shows more than what was sent. Apps don't call anything for it.

| Event | When |
|---|---|
| `received` | The push arrives |
| `displayed` | The notification is posted |
| `suppressed` | Notifications or the channel are turned off, or it's hidden in the foreground |
| `opened` | Tapped |
| `dismissed` | Swiped away or cleared |
| `app_launched` | The app comes to the foreground for the first time since it was started, also after a launch in the background |
| `app_resumed` | The app comes back to the foreground after being in the background |
| `permission_granted`, `permission_denied` | The permission changed since the app last looked |
| `token_refreshed` | The push token changed |

Each event is stored on the device first and sent right away. One that can't be sent is sent later, for up to 30 days.

## Privacy

The SDK sends data to PlingBuddy, the notification service hosted by Zaur Labs, at the configured base URL (by default `https://app.plingbuddy.com/`). The service processes it on the app owner's behalf, as a service provider, to deliver the app's notifications.

**Collected automatically** once `initialize` is called:

| Data | Sent as |
|---|---|
| Installation id, a random id the SDK makes for this install | the request path, `installation_id` |
| Push token (FCM registration token) | `provider_token` |
| App version | `app_version` |
| OS name and version | `operating_system`, `operating_system_version` |
| Whether notifications are allowed | `is_subscribed` |
| What happened to the service's notifications, app opens, permission changes, token refreshes | [Events](#events) |
| Country, language and time zone, only with `fetchLocaleAndTimezone = true` | `country`, `language`, `timezone` |

All of it is linked to the recipient and never used for tracking.

**Provided by your app:** the external id, everything in `RecipientData`, tags and device properties. You decide whether to send these, so you declare them.

**Kept on the device:** the SDK's state (the installation id and its secret, the configuration, the user and the data waiting to be sent) is in one file in the app's no-backup directory, which cloud backup and device transfer leave out. Events wait in the same directory until they're sent. The installation's secret is a credential that never leaves the device except in requests to the service, and isn't declared as collected data. The device's `ANDROID_ID`, which the SDK keeps to notice a state file copied from another phone, is never sent, nor declared.

### Google Play Data safety

Android has no SDK privacy manifest, so this table is the source for your Data safety form:

| Data | Suggested Play data type | Collected | Shared | Purpose |
|---|---|---|---|---|
| Installation id, push token | Device or other IDs | Yes | No¹ | App functionality |
| App version, OS name and version, notification state | App info and performance → Other app performance data | Yes | No¹ | App functionality |
| [Events](#events) of what the user did: notifications opened or dismissed, app opens, permission changes | App activity → App interactions | Yes | No¹ | App functionality, Analytics |
| [Events](#events) the system reports: notifications received, shown or hidden, push token refreshes | App activity → Other actions | Yes | No¹ | App functionality, Analytics |
| Country, language and time zone, only with `fetchLocaleAndTimezone = true` | Personal info → Other info² | Yes | No¹ | App functionality |

¹ The hosted notification service processes the data on the app's behalf, as a service provider, which Play doesn't count as sharing.

² They're the device's settings, not its physical location, so they aren't *Location → Approximate location*.

Users can have this data deleted: [`deleteRecipient`](#deleting-the-user) erases it on the service, for the form's data deletion question.

When a notification has a picture, the device downloads it from the picture's URL, so the server hosting the picture sees the device's IP address. Add the app-provided data you send. Firebase Cloud Messaging has its own data practices. Both PlingBuddy URLs use `https`, and the SDK refuses plain `http` except for a local development backend.

## License

MIT, see [LICENSE](../LICENSE).
