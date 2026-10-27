## 0.0.1

Unreleased.

* Registers the recipient and the device's subscription with PlingBuddy, the notification service hosted by Zaur Labs, and keeps the push token in sync.
  * APNs on iOS, FCM on Android.
  * Talks to the production service, `https://app.plingbuddy.com/`, unless `init(baseUrl:)` names another, such as `PlingBuddy.stagingUrl`.
  * Sends the token again when it changes, when notifications are turned on or off in Settings, and when the app or OS version changes.
* `askForPermission()` asks for permission and offers to open Settings once the system won't prompt any more. The dialog texts can be customized.
* Users:
  * `init(externalId:)` attaches the device to a user: it gives an anonymous recipient the external id, or moves the device when that user already has a recipient or another user signs in.
  * `logout()` moves it to an anonymous recipient.
* `RecipientData` and `SubscriptionData` send profile fields and device properties. `RecipientData.language` takes any language code or tag, such as `da` or `pt-BR`.
* `init(fetchUserLocaleAndTimezone: true)` reads the device's country, language and IANA time zone on every call and sends them with the recipient. Fields set in `RecipientData` win.
* Errors:
  * Failed requests throw `PlingBuddyException`.
  * Transient failures are retried when that can't create duplicates.
  * Records the backend no longer knows are registered again.
* iOS sends the APNs environment (`sandbox` or `production`) the service needs for Apple tokens, ships a privacy manifest, and builds with CocoaPods or Swift Package Manager.
* iOS Notification Service Extension helper, `plingbuddy_extension` (a pod and a Swift package product, without Flutter):
  * `PlingBuddyExtension` reads the push's `notification_id` and shows the service's pushes unchanged.
  * The plugin shares the application, service URL and subscription with the extension through the App Group named by the `PlingBuddyAppGroup` Info.plist key.
