---
description: "Set your app up on PlingBuddy before adding an SDK: create an account and an application, add the APNs and Firebase connections, and find the application id."
---

# Getting started

PlingBuddy is hosted for you, and can't be run on your own servers. Before you add an SDK to your app, set your app up on PlingBuddy. It takes a few minutes in the dashboard, and gives you the application id the SDK starts with.

## 1. Create an account

Sign up at [app.plingbuddy.com](https://app.plingbuddy.com/). You get an email with a link, where you choose your name and password. Then create an organization for your company, or accept an invitation to one your team already has. Applications belong to the organization, so everyone in it can work on them.

## 2. Create the application

Your app is an **application** on PlingBuddy. In the dashboard, add an application, give it your app's name, and optionally a logo (paste its App Store or Google Play link to fetch the icon).

One application covers your app on both iOS and Android.

## 3. Add the connections

PlingBuddy sends notifications through Apple and Google, so it needs your app's credentials for them. In the application's settings, open **Connections** and add one per platform your app runs on:

- **Apple (APNs)**, for iOS:
    - The key file (`.p8`) and its **Key ID**, made in your Apple Developer account under *Certificates, Identifiers & Profiles → Keys*, with Apple Push Notifications service enabled.
    - Your **Team ID**, under *Membership details* in your Apple Developer account.
    - Your app's **bundle ID**, as in Xcode.
    - The **environment**: builds run from Xcode get *Sandbox* push tokens, TestFlight and App Store builds get *Production* ones. Only devices in the connection's environment are sent to.
- **Firebase (FCM)**, for Android:
    - A service account file, from the Firebase console under *Project settings → Service accounts → Generate new private key*.
    - The **Firebase project ID**, under *Project settings → General*. It's in the service account file too.

An application has one connection per provider, so its Apple connection reaches one APNs environment, and that environment decides which iOS builds get notifications:

- *Sandbox* reaches builds run from Xcode, on a device or the simulator. The simulator gets notifications from iOS 16 on.
- *Production* reaches TestFlight and App Store builds.

While you test with builds from Xcode, set the Apple connection to *Sandbox*: on the **Connections** page, choose **Update** on the Apple connection and change its **Environment**. Switch it back to *Production* before you release on TestFlight or the App Store. The switch applies to every iOS device of the application, so once your app is released, a *Sandbox* connection stops its notifications to TestFlight and App Store installs; test development builds on [staging](#staging) then. A device in the other environment still registers, but never gets a notification (see [Troubleshooting](#troubleshooting)).

Without a connection, devices still register, but the service can't send them notifications. If Apple or Google later refuse the credentials, the connection is switched off and the dashboard shows why; update it with working credentials to turn it back on. A device whose push token Apple or Google reject stops getting notifications, and its page in the dashboard shows the error.

## 4. Find the application id

The application id is shown on the application's **Settings** page in the dashboard. You pass it to the SDK when it starts, as `applicationId`.

It's not a secret: it's built into your app, where anyone can read it.

## 5. Add the SDK

Pick your platform and follow its setup:

- [iOS](ios/index.md)
- [Android](android/index.md)
- [Flutter](flutter/index.md)

Once a device has registered, it shows up in the dashboard as a recipient. To try a notification on your own phone, open its recipient in the dashboard, add the device as a **test device**, and send a test campaign.

Moving from another push service? [Migrating](migrating.md) covers importing your users and devices.

## Troubleshooting

**A device registered, but a notification never arrives on iOS.** Registering succeeds in either APNs environment, but the service only sends to devices in the Apple connection's environment. A test campaign lists such a device under **Failed**, naming both environments; a regular campaign leaves it out without a word. Open the device in the dashboard, compare its **Environment** with the Apple connection's, and change the connection's environment as in [Add the connections](#3-add-the-connections).

## Staging

PlingBuddy also has a staging environment, `https://staging.plingbuddy.com/`, for trying your app before release. It's separate from production: it has its own accounts and applications, so create the application there again and use its application id, with the SDK's staging constant as `baseUrl` (see your platform's setup).

Access to staging is granted on request: contact us at [kontakt@zaur.dk](mailto:kontakt@zaur.dk). Staging is for testing only; if it's used for an app in production, its access is turned off.

## Identity verification

If your app has its own sign-in, turn on [identity verification](concepts.md#identity-verification) before release, so nobody can pose as one of your users. It's also what lets a signed-in user delete their data from the app.
