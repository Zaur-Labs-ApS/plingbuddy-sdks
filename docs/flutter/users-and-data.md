---
description: "Log users in and out with the PlingBuddy Flutter plugin, send recipient data, tags, preferences, country, language and time zone, and verify identities."
---

# Users and data

## Users

The SDK works without users: a device without one belongs to an anonymous recipient.

```dart title="Dart"
await plingBuddy.login('user-42'); // the user signed in
await plingBuddy.logout();          // the user signed out
```

- `login` gives the anonymous recipient the external id, or, when another recipient already has it (the user signed in on another device first), moves the device to that recipient.
- `login` with another user moves the device to that user's recipient, and forgets the previous user's data. Logging out moves the device to a new anonymous recipient, so the previous user no longer receives its notifications. Logging out also clears the recipient data and tags on the device; the service gives the new anonymous recipient the old one's language, country, time zone and notification preference.
- When the app knows its user at launch, pass it to `initialize(..., externalId: 'user-42')`, so the first request already names the user.
- The SDK remembers the user, so `initialize` without an `externalId` keeps it.

### Identity verification

If the application has [identity verification](../concepts.md#identity-verification) turned on, give `Configuration` an `identityTokenProvider` that gets a token for the user from your own backend. The SDK asks it whenever it needs a token, and waits at most 10 seconds for the answer:

```dart title="Dart"
await plingBuddy.initialize(Configuration(
  applicationId: '<your application id>',
  identityTokenProvider: (externalId) => myBackend.plingBuddyToken(externalId),
));
```

- Throw when you can't get a token right now, for example when your backend answers a 5xx, the network fails or the request times out: the SDK asks again later, and reports `identity_setup_error` to the [error listener](errors.md).
- Return null only when there's no token for this user. After the service refused a request for identity, that stops the sync until the next `login`, `logout` or `initialize`.
- You can also pass a token to `login('user-42', identityToken: token)`.
- Tokens are kept in memory only, so for a signed-in user the SDK asks the provider before its first request in each process, whether or not the application verifies identities yet. Set the provider only once your backend can answer.
- After `dispose()`, the provider isn't asked until the next call; see [Cleaning up](usage.md#cleaning-up).
- Without identity verification, a signed-in user can't be deleted from the app; see [Deleting the user](deleting-the-user.md).

## Recipient data, tags and device properties

```dart title="Dart"
await plingBuddy.setRecipientData(const RecipientData(
  email: 'jane@example.com',
  country: 'DK',            // ISO 3166-1 alpha-2
  language: 'da',           // or a tag such as 'pt-BR'
  timezone: 'Europe/Copenhagen',
  metadata: {'plan': 'pro'},
));
await plingBuddy.setTags({'plan': 'pro', 'level': 3, 'beta': true});
await plingBuddy.removeTags(['beta']);
await plingBuddy.setDeviceProperties({'model': 'Pixel 9'});
```

- A text field (`email`, `country`, `language`, `timezone`) left null is unchanged, and `''` clears it.
- `metadata`, tags and device properties are merged into what the service has, so a key that's left out isn't removed; remove a tag with `removeTags`.
- Data is checked when it's passed in: an external id of 1 to 255 characters without whitespace at either end; at most 100 tags, keys of 1 to 64 characters, values that are text of at most 255 characters, a finite number between -10^15 and 10^15 or a bool; a valid email of at most 254 characters; a two-letter country. Invalid data is reported and not stored.
- `initialize` also takes `recipientData` and `deviceProperties`, for data the app has at launch. Of the recipient data, only fields that changed since the last launch are sent.

## Notification preference

Users can choose in your app whether they want all notifications or only the required ones (receipts, security alerts and the like). Campaigns are marked required or promotional in the dashboard, and a promotional campaign leaves out every user who chose required only.

```dart title="Dart"
await plingBuddy.setNotificationPreference(NotificationPreference.required);
```

- It belongs to the user, like tags: when they're signed in on several devices, the last choice sent from any of them applies. A user the service was never told about gets all notifications.
- `RecipientData(notificationPreference: ...)` sets it too, also through `initialize`. But a preference passed to `initialize` is your choice for whoever is signed in at that launch, so it's sent again for the signed-in user at the next `initialize` after a login.
- Signing in from anonymous doesn't send the device's choice, so a user who already exists keeps theirs. To apply the choice made before signing in, call `setNotificationPreference` again after `login`.
- The SDK doesn't read the preference back from the service, so keep the value your settings screen shows yourself.

## Country, language and time zone

With `fetchLocaleAndTimezone: true`, the SDK reads the recipient's country, language and time zone from the device, instead of the app setting them:

```dart title="Dart"
await plingBuddy.initialize(const Configuration(
  applicationId: '<your application id>',
  fetchLocaleAndTimezone: true,
));
```

- **Country:** the region of the device's language and region settings, such as `DK`, sent as the device reports it. The service ignores a region that isn't a country, such as `419` (Latin America).
- **Language:** the first language in the device's settings, or the one the user chose for this app, as a tag such as `da-DK`. The service keeps only the language, `da`, since the country covers the region.
- **Time zone:** the full IANA name, such as `Europe/Copenhagen`, never an abbreviation like `CET`.
- A field the app sets with `setRecipientData` is sent as given; only the others are filled in from the device. Clearing an app-set field gives it back to the device's value.
- They're sent with every update, so a new time zone after travelling, or a changed language, reaches the service the next time the app starts or comes to the foreground.
- What the service does with these fields (campaign languages, sending in each recipient's time zone, audiences) is in [Concepts](../concepts.md#audiences-languages-and-time-zones). Without them, a recipient gets the default language and is left out by audience filters that pick values (*is one of*), though it matches *is none of*.
- Turning it off again stops sending them but doesn't clear what was sent.
- It's off by default. Turned on, the SDK collects this data itself; see [Privacy](privacy.md).

