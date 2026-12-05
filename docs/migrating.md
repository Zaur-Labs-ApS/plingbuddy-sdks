---
description: "Move to PlingBuddy from another push service: import recipients and devices from a CSV file or OneSignal, then ship the SDK, which takes the devices over."
---

# Migrating

Moving from another push service, you can bring your users and their devices with you, so they keep getting notifications before every user has updated to a version of your app with the PlingBuddy SDK.

## 1. Import your recipients and devices

In the dashboard, open the application's recipients and choose **Import**. There are two sources:

- **A CSV file**, from the template the dashboard gives you. It has a row per device, with the recipient's columns repeated on each: `external_id`, `email`, `language`, `country`, `timezone`, `platform`, `environment`, `push_token`, `app_version`, `os_version`, `subscribed`, `last_seen_at`, `created_at`, and a `tag:<key>` column per tag. Only the columns you have are needed: an `external_id` or a `push_token` column, and `platform` (`ios` or `android`) with `push_token`. A new iOS device needs `environment` (`sandbox` for builds run from Xcode, `production` for TestFlight and the App Store); a row for one without it is skipped. A row without a push token imports only the recipient. A file is at most 50 MB.
- **A OneSignal app**: give its OneSignal App ID and App API key, and the service asks OneSignal for its export. The key is only used to start the export and is never stored. OneSignal's export doesn't say whether an iOS token is from Xcode builds (*Sandbox*) or from TestFlight and the App Store (*Production*), so the form asks; that's only a guess for devices the service doesn't know yet.

What an import does:

- It adds and updates, and an empty value never replaces one the service has. A `subscribed` of false turns a device off. The one thing it deletes is an anonymous recipient your app made that's left without devices once the import moves its device to an imported user.
- Recipients are matched by external id, devices by push token. From OneSignal, only iOS and Android push subscriptions are imported.
- Rows that can't be imported are skipped, and the first 1,000 are listed with why; the rest of the file goes on. Tags follow the tag rules (keys of 1 to 64 characters, values of at most 255, at most 100 per recipient). In a CSV file, a row with a tag that breaks them is skipped, and a `tag:` column whose key is too long refuses the file; from OneSignal, such a row is imported without its tags. A row that would give its recipient more than 100 tags is imported without its tags.
- An imported device keeps its last-seen time, so dormant devices don't count as engaged.
- One import runs at a time per application. Its page shows the progress, and finished imports are kept for 60 days.

The imported devices get campaigns right away, through the connections you added in [Getting started](getting-started.md#3-add-the-connections).

## 2. Ship your app with the SDK

When a user updates, the SDK's first call sends the device's push token, and the service hands the imported device over to it, with its history. Each imported device is taken over once, by the first installation that sends its token.

- **Pass your user to `initialize` at every launch, the first one included.** The user the app gives is the one that counts, over the user the import gave the device. An app that only logs the user in after `initialize` moves the device through a new anonymous recipient once.
- **Keep the old SDK's push handling out.** The PlingBuddy SDK shows the service's notifications itself; remove the other service's SDK, or make sure it doesn't also show them.
- Until a device is taken over, its page in the dashboard shows it as waiting for the app.
