# Privacy

The SDK sends data to PlingBuddy, the notification service hosted by Zaur Labs, at the configured `baseUrl` (by default `https://app.plingbuddy.com/`). The service processes it on your behalf, as a service provider, to deliver your app's notifications.

## Collected automatically

Once `initialize` is called:

| Data | Sent as |
|---|---|
| Installation id, a random id the SDK makes for this install | the request path, `installation_id` |
| Push token (FCM registration token) | `provider_token` |
| App version | `app_version` |
| OS name and version | `operating_system`, `operating_system_version` |
| Whether notifications are allowed | `is_subscribed` |
| What happened to the service's notifications, app opens, permission changes, token refreshes | [Events](events.md) |
| Country, language and time zone, only with `fetchLocaleAndTimezone = true` | `country`, `language`, `timezone` |

All of it is linked to the recipient and never used for tracking. The events are also used for analytics: the dashboard's numbers on how your notifications are received and opened.

## Provided by your app

The external id, everything in `RecipientData` (email, country, language, time zone, metadata, notification preference), tags and device properties. You decide whether to send these, so you declare them. With `fetchLocaleAndTimezone = true` the country, language and time zone count as collected by the SDK instead.

## Google Play Data safety

Android has no SDK privacy manifest, so this table is the source for your Data safety form:

| Data | Suggested Play data type | Collected | Shared | Purpose |
|---|---|---|---|---|
| Installation id, push token | Device or other IDs | Yes | No¹ | App functionality |
| App version, OS name and version, notification state | App info and performance → Other app performance data | Yes | No¹ | App functionality |
| [Events](events.md) of what the user did: notifications opened or dismissed, app opens, permission changes | App activity → App interactions | Yes | No¹ | App functionality, Analytics |
| [Events](events.md) the system reports: notifications received, shown or hidden, push token refreshes | App activity → Other actions | Yes | No¹ | App functionality, Analytics |
| Country, language and time zone, only with `fetchLocaleAndTimezone = true` | Personal info → Other info² | Yes | No¹ | App functionality |

¹ The hosted notification service processes the data on the app's behalf, as a service provider, which Play doesn't count as sharing.

² They're the device's settings, not its physical location, so they aren't *Location → Approximate location*.

Users can have this data deleted: [`deleteRecipient`](deleting-the-user.md) erases it on the service, for the form's data deletion question.

When a notification has a picture, the device downloads it from the picture's URL, so the server hosting the picture sees the device's IP address, as with any web request.

Add the app-provided data you send, such as email or user id. Firebase Cloud Messaging has its own data practices; see Firebase's documentation for what to declare for it.

## Kept on the device

The SDK's state (the installation id and its secret, the configuration, the user and the data waiting to be sent) is one file in the app's no-backup directory, which cloud backup and device transfer leave out. Events wait in the same directory until they're sent, for at most 30 days.

The installation's secret is a credential that never leaves the device except in requests to the service, and isn't declared as collected data. The device's `ANDROID_ID`, which the SDK keeps to notice a state file copied from another phone, is never sent, nor declared.

Both PlingBuddy URLs use `https`, so the data is encrypted in transit; the SDK refuses plain `http` except for a local development backend.

## Your privacy policy

Your app's privacy policy should say that this data is sent to PlingBuddy, the notification service hosted by Zaur Labs, which processes it on your behalf to deliver the app's notifications. With `fetchLocaleAndTimezone = true`, also name the country, language and time zone. Today the service stores them with the recipient and shows them to you in its dashboard; it doesn't yet use them to choose which notifications a user gets or when. Describe that use in your policy once you rely on it.
