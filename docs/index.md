---
description: "Add push notifications to your iOS, Android or Flutter app with the PlingBuddy SDKs: devices, users, notifications and events, on a hosted service."
---

# PlingBuddy SDKs

PlingBuddy is a hosted notification service. Its SDKs register your app's devices with the service, keep them in sync, show the service's push notifications where the platform needs the app to, and report what happens to them, so the dashboard shows more than what was sent.

It's hosted for you: you create an account and your app's application in the PlingBuddy dashboard, and the SDK needs nothing but its **application id** to start. [Getting started](getting-started.md) walks through it.

## Pick your platform

| SDK | For | Push provider |
|---|---|---|
| [iOS](ios/index.md) (Swift: `PlingBuddySDK` and `PlingBuddyExtension`) | iOS 15 and later | Apple Push Notification service (APNs) |
| [Android](android/index.md) (Kotlin: `com.plingbuddy:plingbuddy-android`) | Android 7.0 (API 24) and later | Firebase Cloud Messaging (FCM) |
| [Flutter](flutter/index.md) (plugin `plingbuddy`) | iOS and Android apps built with Flutter | APNs on iOS, FCM on Android |

The Flutter plugin is built on the iOS and Android SDKs, so the three behave the same and use the same names.

New to PlingBuddy? Start with [Getting started](getting-started.md), then read [Concepts](concepts.md): it explains applications, users, installations and the notification preference once, for every platform.

## Versions

These docs are versioned with the SDKs. Pick your SDK's version in the selector at the top of the page; the newest release is the default, and the unreleased version describes what's on its way and isn't released yet.
