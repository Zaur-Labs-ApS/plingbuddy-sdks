---
description: "The PlingBuddy Android SDK in Kotlin: register devices over Firebase Cloud Messaging, show notifications, sync users and data. Android 7.0 or later."
---

# Android SDK

The PlingBuddy Android SDK registers your app's devices with PlingBuddy, keeps them in sync, shows the service's push notifications, and reports what happens to them. It's written in Kotlin, uses Firebase Cloud Messaging (FCM), and works from Java too, except for the identity token provider, which has to be written in Kotlin.

It needs Android 7.0 (API 24) or later, and the app has to compile against API 35 or higher with JDK 17 or later.

Before you install it, create your app's application in the PlingBuddy dashboard and add its Firebase connection; [Getting started](../getting-started.md) walks through it.

## Install

The SDK is on Maven Central as `com.plingbuddy:plingbuddy-android`. Add it to the app module:

```kotlin title="Kotlin (app/build.gradle.kts)"
dependencies {
    implementation("com.plingbuddy:plingbuddy-android:1.1.0")
}
```

New Android projects list `mavenCentral()` among their repositories already; if yours doesn't, add it to `dependencyResolutionManagement` in `settings.gradle.kts`. The SDK brings `firebase-messaging` with it.

The SDK's manifest declares `INTERNET` and `POST_NOTIFICATIONS`, so the app needs no permission entries of its own.

## Next steps

1. [Setup](setup.md): Firebase, starting the SDK and asking for permission.
2. [Users and data](users-and-data.md): signing users in and out, and the data you can send about them.
3. [Notifications](notifications.md): how the SDK shows notifications, and the channel, icon and colour.
4. [Privacy](privacy.md): what the SDK collects, for your Google Play Data safety form.
