---
description: "Set up the PlingBuddy Android SDK: Firebase, initialize in your Application's onCreate, configuration and asking for notification permission."
---

# Setup

## Firebase

1. Create a Firebase project, register your Android app in it and download `google-services.json` into your app module.
2. Apply the Google services Gradle plugin, `com.google.gms.google-services`, to the app module.

Without Firebase set up, the SDK still runs, but never gets a push token.

## Start the SDK

Start the SDK in your `Application`'s `onCreate`, so it also runs when a push starts the app's process:

```kotlin title="Kotlin"
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        PlingBuddy.initialize(this, Configuration(applicationId = "<your application id>"))
    }
}
```

- `initialize` only does something in the app's main process; in any other process it's ignored.
- When the app knows its user at launch, pass it as well, so the first request already names the user: `initialize(this, configuration, externalId = "user-42")`. See [Users and data](users-and-data.md).
- `initialize` can be called again. Each call replaces the whole configuration, so pass every setting again, `baseUrl` included: a configuration without it goes to production, which starts a new installation there and forgets the stored user and data (see [Concepts](../concepts.md#application-and-environments)).
- A configuration with a blank `applicationId` or an invalid `baseUrl` is reported as `invalid_argument` and the whole call is ignored; the SDK keeps the configuration it had.

### Configuration

| Parameter | Default | |
|---|---|---|
| `applicationId` | | Your application's id, from its settings page in the dashboard ([Getting started](../getting-started.md#4-find-the-application-id)). |
| `baseUrl` | `PlingBuddy.PRODUCTION_URL` | `PlingBuddy.STAGING_URL` for [staging](../concepts.md#application-and-environments). It must be `https`, except for a local development server (`localhost` or a private address). |
| `showNotificationsInForeground` | `null`: shown | Whether the service's notifications show while the app is open. See [Notifications](notifications.md). |
| `fetchLocaleAndTimezone` | `false` | Fill in the user's country, language and time zone from the device. See [Users and data](users-and-data.md#country-language-and-time-zone). |
| `identityTokenProvider` | `null` | For applications with [identity verification](users-and-data.md#identity-verification). |

For staging:

```kotlin title="Kotlin"
PlingBuddy.initialize(this, Configuration(
    applicationId = "<your staging application id>",
    baseUrl = PlingBuddy.STAGING_URL,
))
```

## Ask for permission

Ask when the app wants to offer notifications:

```kotlin title="Kotlin"
lifecycleScope.launch {
    val allowed = PlingBuddy.askForPermission()
}
```

- It shows the system prompt while Android still allows it, and once it doesn't (the user denied it), a dialog offering the app's notification settings. It answers whether notifications are allowed afterwards.
- Change the dialog's texts with a `SettingsPrompt`:

```kotlin title="Kotlin"
val allowed = PlingBuddy.askForPermission(SettingsPrompt(
    title = "Notifications are off",
    message = "Open Settings to turn them on.",
    openButton = "Open Settings",
    cancelButton = "Not now",
))
```

- Java and other callers without coroutines use the overloads with a callback, here and for `deleteRecipient` and `pushToken`.

On Android 13+, the system prompt only appears for apps that target API 33 or higher. For apps that target lower, Android shows its own prompt when the app creates its first notification channel; `askForPermission` then shows the Settings dialog instead.

`PlingBuddy.permissionStatus()` reads the permission without prompting: `GRANTED`, `DENIED` or `NOT_DETERMINED`. `PermissionStatus` also has `PROVISIONAL`, which only iOS uses; Android never answers it, but a `when` over the enum has to cover it. `PlingBuddy.pushToken()` answers the FCM token while notifications are allowed, and otherwise `null`; it gives up after 15 seconds without one.
