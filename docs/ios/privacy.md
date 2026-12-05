---
description: "What the PlingBuddy iOS SDK collects and keeps, for your App Store privacy details and privacy policy, and how long the service keeps it."
---

# Privacy

The SDK sends data to PlingBuddy, the hosted notification service, at the configured `baseUrl` (by default `https://app.plingbuddy.com/`). The service processes it on your behalf, as a service provider, to deliver your app's notifications.

## Collected automatically

Once `initialize` is called:

| Data | Sent as |
|---|---|
| Installation id, a random id the SDK makes for this install | the request path, `installation_id` |
| APNs device token | `provider_token` |
| App version | `app_version` |
| OS name and version | `operating_system`, `operating_system_version` |
| Whether notifications are allowed | `is_subscribed` |
| APNs environment (`sandbox` or `production`) | `environment` |
| What happened to the service's notifications, app opens, permission changes, token refreshes | [Events](events.md) |
| Country, language and time zone, only with `fetchLocaleAndTimezone: true` | `country`, `language`, `timezone` |

All of it is linked to the recipient and never used for tracking. The events are also shown to you in the dashboard, on each device's page: what the device reported for each notification it was sent.

## Provided by your app

The external id, everything in `RecipientData` (email, country, language, time zone, metadata, notification preference), tags and device properties. You decide whether to send these, so you declare them. With `fetchLocaleAndTimezone: true` the country, language and time zone count as collected by the SDK instead.

## App Store privacy details

The SDK ships privacy manifests (`PrivacyInfo.xcprivacy`) that declare the automatically collected data:

- The installation id and the push token as *Device ID*.
- The events of what the user did (opened a notification or the app, changed the permission) as *Product Interaction*, and the delivery receipts (received, shown, hidden) and token refreshes as *Other Usage Data*.
- The rest as *Other Data Types*, including the country, language and time zone `fetchLocaleAndTimezone` sends. They're the device's settings, not where it is, so they aren't *Coarse Location*.
- All linked to the user and not used for tracking. Everything is for *App Functionality*; the events also for *Analytics*.

The SDK uses no required-reason API. The extension's module ships its own manifest, with the `received` event as *Other Usage Data*. Xcode includes them in the app's privacy report. Add the app-provided data you send to your app's own privacy details, for example *Email Address* or *User ID*.

Users can have this data deleted: [`deleteRecipient`](deleting-the-user.md) erases it on the service.

## Kept on the device

- **The state file:** one file in a directory of its own, in the App Group, or else in Application Support. It holds the installation id and its secret, the configuration, the user and the data waiting to be sent.
    - The directory is excluded from backup.
    - The file is readable after the first unlock.
    - It's never in `UserDefaults` or the keychain. A device-to-device transfer can still copy it, so the SDK notices a file made on another phone and starts a new installation, never using that phone's.
- **Events** wait in the same container until they're sent, for at most 30 days.
- The SDK also remembers which notifications it reported as shown.

The installation's secret is a credential that only leaves the device in requests to the service, and isn't declared as collected data. `identifierForVendor`, which the SDK keeps to notice a state file copied from another phone, is never sent, nor declared.

Both PlingBuddy URLs use `https`, so the data is encrypted in transit; the SDK refuses plain `http` except for a local development backend.

## How long the service keeps it

- A device that can no longer get notifications (they were turned off, or Apple or Google refused its push token at a send, as they do once the app is uninstalled) is deleted 24 months after its last activity; one that can still get them is kept. A recipient left without devices is deleted 12 months after it was last seen.
- Notifications sent are kept for 365 days, and events for 90 days.
- [Deleting the user](deleting-the-user.md) erases their recipient once the deletion reaches the service (the call answers *deleted*; a *pending* one is sent later, and a *refused* one erases nothing); the service then keeps only a record of the deletion for 90 days.

## Your privacy policy

Your app's privacy policy should say that this data is sent to PlingBuddy, the hosted notification service, which processes it on your behalf to deliver the app's notifications. With `fetchLocaleAndTimezone: true`, also name the country, language and time zone. The service uses them, whether the SDK reads them or your app sets them, to pick the language of a campaign's text, to send campaigns at a time of day in the user's time zone, and in the audiences you build to choose who gets a campaign; describe those uses in your policy.
