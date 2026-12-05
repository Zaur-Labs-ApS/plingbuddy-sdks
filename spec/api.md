# PlingBuddy SDK API

The canonical API every PlingBuddy SDK offers, and the behaviour behind it. The Android SDK (Kotlin), the iOS SDK (Swift), the bridge (`spec/bridge.md`) and every framework SDK use these names; only the calling style and the spelling conventions follow the language: Kotlin `suspend` functions plus callback overloads and `PRODUCTION_URL`-style constants, Swift `async`, Dart `Future`. Android's `initialize` and `handleIntent` also take a `Context`, and Android's `Bridge.shared(context)` one too. The design and its reasons are in `docs/internal/design/native-brain.md`; the backend's contract is its `SDK_CHANGELOG.md` and `/sdk/v1/schema/`. The conformance scenarios in `spec/conformance/` test what this file says.

## Constants

| Name | Value |
|---|---|
| `productionUrl` | `https://app.plingbuddy.com/`, the default `baseUrl` |
| `stagingUrl` | `https://staging.plingbuddy.com/` |

## Configuration

Passed to `initialize`. Persisted in the state file, except `identityTokenProvider`, which is a callback.

| Field | Type | Default | Meaning |
|---|---|---|---|
| `applicationId` | string | required | The application's id, from its settings page in the dashboard. Must not be blank. |
| `baseUrl` | string | `productionUrl` | The service's root: an absolute `https` URL with a host. It may have a path prefix (`https://example.com/push`). A trailing slash is added, and endpoints are resolved relative to it (`sdk/v1/...`), so the prefix is kept. `http` is accepted only for a local development backend: `localhost`, a loopback address (`127.0.0.0/8`, `::1`), the Android emulator's `10.0.2.2`, or a private network address (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`). The secret and identity tokens travel in every request, so they must never cross the internet in cleartext. |
| `showNotificationsInForeground` | bool or null | null | Whether the service's notifications are shown while the app is in the foreground. Null is the platform default: Android shows them, iOS hides them. |
| `fetchLocaleAndTimezone` | bool | false | Whether the device's language, region and time zone fill in the recipient fields the app hasn't set (below). |
| `identityTokenProvider` | callback `(externalId) → token or null`, which throws for a transient failure | none | Asked for an identity token when the brain needs one for a signed-in user (*Identity*). |

The **scope** is the pair (`applicationId`, normalized `baseUrl`). A different scope than the stored one starts a new installation, resets the desired state and empties the event queue.

## Operations

Every operation returns as soon as its change is saved on the device, never after a network call, except `deleteRecipient`, which waits for the backend's answer to its first attempt. Nothing throws: errors are reported (*Errors*) and the operation answers its default. `deleteRecipient` is the exception for a failure it keeps retrying: that answers `pending`, not its default `refused`.

| Operation | Answers | Meaning |
|---|---|---|
| `initialize(configuration, externalId?, recipientData?, deviceProperties?)` | nothing | Starts the SDK, or applies new values when called again. |
| `login(externalId, identityToken?)` | nothing | The app's signed-in user. |
| `logout()` | nothing | No user. A signed-in device moves to a new anonymous recipient. |
| `setRecipientData(recipientData)` | nothing | Sets fields of the current user's recipient. |
| `setNotificationPreference(preference)` | nothing | Sets which notifications the current user wants: `all`, or only the `required` ones. |
| `setTags(tags)` | nothing | Sets tags of the current user's recipient. |
| `removeTags(keys)` | nothing | Removes tags of the current user's recipient. |
| `setDeviceProperties(properties)` | nothing | Replaces the device's properties. |
| `deleteRecipient()` | `deleted`, `pending` or `refused`; default `refused` | Erases the current user's recipient on the backend, with all their devices and history (the right to erasure), then forgets the user on the device. |
| `askForPermission(settingsPrompt?)` | bool, default false | Prompts for notification permission if the system still allows it, or offers the system Settings when it was denied for good. Answers whether notifications are allowed afterwards. |
| `permissionStatus()` | `granted`, `provisional`, `denied` or `notDetermined`; default `notDetermined` | The current permission, without prompting. `provisional` is iOS only. |
| `pushToken()` | string or null, default null | The push token, only while notifications are allowed. |
| `setErrorListener(listener?)` | nothing | Native SDKs only: a callback for reported errors (*Errors*). Null removes it. Works before `initialize`. |

**Before the first `initialize`** in the process, every operation in the table except `setErrorListener` reports `not_initialized`, keeps nothing and answers its default. The platform hooks and the native notification handling (showing notifications, taps, dismissals and their events) don't need `initialize`: they work from the persisted state.

### `initialize`

Applies, in this order:
1. **The configuration.** An invalid one (blank `applicationId`, a `baseUrl` the *Configuration* table doesn't allow) is reported as `invalid_argument` and the whole call is ignored. If the call isn't the first, the previous configuration stays. A new scope resets the state (*Configuration*).
2. **`externalId`.** A non-null id follows the rules of `login` without a token. Null keeps the stored user, anonymous or not.
3. **`recipientData`.** Like `setRecipientData`, except that only the fields whose value differs from the record are marked dirty, so an app that passes the same data at every launch sends it once.
4. **`deviceProperties`.** Like `setDeviceProperties`. Null keeps the stored properties.

Each `initialize`:
- allows one new installation after a `404` again (*Sync*);
- restarts a sync that a refusal stopped;
- clears an identity setup error.

### `login(externalId, identityToken?)`

- The id must be valid (*Data rules*), or the call is reported and ignored.
- **Same user as stored:** only a non-null `identityToken` is kept.
- **From anonymous:** stores the user and marks the whole record dirty. The backend gives the anonymous recipient the external id, or moves the device to an existing recipient, which may not have the record.
  - The notification preference is the exception: it's removed from the record, sent or not, so an existing user keeps the preference the backend has for them. An app that wants the device's choice to apply sets it again after `login`.
  - A preference that `initialize`'s `recipientData` carries is the app's choice for whoever is signed in at that call: after such a login the record doesn't hold it, so the next `initialize` that passes it sends it for the signed-in user.
- **Another signed-in user (a user switch):** stores the user and clears the record, because it belonged to the other user.
- `identityToken`, when given, is kept in memory for this user (*Identity*).

### `logout()`

- **From a signed-in user:** stores anonymous, clears the record and forgets the identity token. The backend moves the device to a new anonymous recipient, which takes the old recipient's language, country and time zone.
- **While anonymous:** nothing changes, and nothing is sent.

### `setRecipientData(recipientData)`

`RecipientData` has `email`, `country`, `language`, `timezone`, `metadata` (a JSON object) and `notificationPreference` (below).
- A field left out (null) is unchanged.
- `""` clears `email`, `language`, `timezone` or `country`.
- `metadata` sets the keys it contains; a key can't be removed, because the backend merges metadata.
- Every field passed is marked dirty, even when its value is unchanged: another device of the same user may have changed it since.

### `setNotificationPreference(preference)`

Users choose in the app whether they want all notifications, or only the required ones (receipts, security alerts and the like); a promotional campaign leaves out every user who chose `required`.
- `preference` is `all` or `required`, the platform's enum. It's the same as `setRecipientData` with only `notificationPreference` set.
- It belongs to the user, like tags: the last call from any of the user's devices sets it. A user the backend was never told about has `all`.
- There's no getter: the backend never sends the preference back, so the device can't know what another device set.
- Logging out, or switching to another user, clears it with the rest of the record; the backend carries the old user's preference to the new anonymous recipient by itself.

### `setTags(tags)` and `removeTags(keys)`

- `setTags` takes a map of tag keys to a string, a number or a bool. It sets those keys and marks them dirty, even when unchanged.
- `removeTags` marks the keys as removed and dirty; the next `PUT` sends them as `null`. Removing a tag that isn't there is fine.

### `setDeviceProperties(properties)`

Replaces the device's properties with the JSON object given. They're sent in full on every `PUT`, and the backend merges them into what it has, so a key left out isn't removed there.

### `deleteRecipient()`

For the app's "delete my account" (GDPR Art. 17, App Store guideline 5.1.1(v)). The backend deletes the recipient this installation is on, every device of that user (this one and the others), the notifications sent to them and every event about them. It can't be undone.

- The call saves a **pending deletion** of the current user, signed in or anonymous, in the state file, so it survives a relaunch and is sent until the backend answers it for good (*Deleting the recipient*). A deletion that can't be saved, or a state that can't be read, answers `refused` with `storage_error`: kept in memory only, it would be lost at a relaunch while the app waits for it.
- It answers when the first attempt ends:
  - `deleted`: the backend erased the recipient, and the device forgot the user (below);
  - `pending`: a transient failure. The SDK keeps trying, at the catch-up and at every later `initialize`;
  - `refused`: the backend won't delete it, or the device couldn't save the request (above). That's reported as an error. The user and their data stay on the device as they were; the pending deletion is dropped and the calls held meanwhile are applied. A signed-in user can only be deleted when the application verifies identities: otherwise the answer is `refused` with `identity_verification_required`, and the app's backend has to erase the user another way.
- Calling it again while a deletion is pending joins that deletion and starts an attempt now. A call that can't run yet because the state can't be read (before the first unlock) answers `pending` and runs once it can; until then it waits in memory, like the other calls made then, so a restart before the unlock loses it.
- **Calls made while a deletion is pending** (every operation that changes the state, and `initialize`'s user, data and scope) are held in memory and applied in order once the deletion ends, deleted or refused. They aren't saved, so a relaunch before then loses them; the app passes its user and data to the next `initialize` anyway. `initialize`'s configuration in the same scope (foreground presentation, the locale switch, the identity token provider) applies at once.
- **Once deleted**, the device forgets everything it held for the user: it gets new installation credentials and revision, no accepted values, anonymous with an empty record, no device properties, no identity tokens and an empty event queue. The new installation isn't sent until the next foreground, or sooner when the app gives it something to send: a user, a change to the record or device properties.
- The user's other devices aren't told. Their next `PUT` makes their installation again (`201`), on the same user if the app is still signed in there. Signing the user out on their other devices is the app's job.

### `askForPermission(settingsPrompt?)`

- `settingsPrompt` holds the texts of the dialog that offers the system Settings: `title`, `message`, `openButton`, `cancelButton`, each optional. The SDKs ship the same default texts.
- If the system can still prompt, it prompts. If permission was denied for good, it shows the dialog and answers false.
- Concurrent calls share one prompt or one dialog.
- Afterwards the device facts are read again, so a granted permission and its token reach the backend with the next `PUT`, and the retrying event sender runs a round.

### `permissionStatus()` and `pushToken()`

- `permissionStatus()` never prompts.
- `pushToken()` answers the platform's token (FCM on Android; APNs as lowercase hex on iOS) only while notifications are allowed. A token request gives up after **15 s** and answers null, because FCM and APNs hang when offline. Concurrent requests share one platform request.

## Data rules

The app's data is checked when it's passed in. Invalid data is reported as `invalid_argument`, naming the field, and nothing of that call is stored. Lengths are counted in Unicode code points, as the backend counts them.

| Data | Rule |
|---|---|
| `externalId` | 1–255 code points, no NUL, no leading or trailing whitespace. The backend trims whitespace, so `" "` would arrive as anonymous. |
| Identity token | Printable ASCII without spaces (`!` to `~`), since it goes in a header. A provider's token that breaks it is reported and not used. |
| `email` | `""`, or at most 254 code points whose whole value matches `[^\s@]+@[^\s@]+\.[^\s@]+`, where `\s` is any Unicode whitespace (a trailing newline or a no-break space fails). |
| `country` | `""`, or two ASCII letters in either case; it's stored upper-cased. |
| `language`, `timezone` | Any string without NUL; sent as given. The backend ignores a value it doesn't know. |
| `notificationPreference` | `all` or `required`, by the platform's enum type; sent as `notification_preference`. |
| `metadata`, device properties | A JSON object. No NUL in any key or string at any depth, and no NaN or infinity. |
| Tag keys | 1–64 code points, no NUL. |
| Tag values | A string of at most 255 code points without NUL; a finite number whose absolute value is below 10^15; or a bool. |
| Tag count | At most 100 tags with a value in the record after the call. |

The backend counts tags after merging with what it stores, and two devices of one user can each add 60, so a `400` on tags can still happen (*Refusals*).

## What a `PUT` carries

`PUT sdk/v1/installations/<installation id>/`, relative to `baseUrl`, with the JSON body below and, when the brain has an identity token for the user, `Authorization: Bearer <token>`.

| Field | Value |
|---|---|
| `application_id` | From the configuration. |
| `installation_secret` | 32 bytes from the cryptographic random source, as unpadded base64url (43 characters of `[A-Za-z0-9_-]`). |
| `revision` | The snapshot's revision (*Sync*). |
| `external_id` | The stored user, or `null` when anonymous. Always present. |
| `recipient` | Only what has to be sent (below). Left out when that's nothing. |
| `provider` | `firebase` on Android, `apple` on iOS. |
| `provider_token` | The push token, or `null` without permission. |
| `environment` | iOS only: `sandbox` when the app's `aps-environment` entitlement is `development` (also every simulator build), otherwise `production`. Android sends none. |
| `is_subscribed` | Whether `provider_token` is non-null. |
| `app_version` | Android `versionName`, iOS `CFBundleShortVersionString`. |
| `operating_system` | `android` or `ios`. |
| `operating_system_version` | The short version: Android `Build.VERSION.RELEASE` (`14`), iOS `UIDevice.current.systemVersion` (`17.5`). |
| `device_properties` | The full map the app set, `{}` when none. |

- `app_version`, `operating_system` and `operating_system_version` are cut to 255 code points.
- The device facts (token, permission, versions, environment) are read again before every `PUT`. That's how a permission granted in the system Settings is picked up.
- When permission is granted but the token can't be read (a timeout, offline), the last token the backend accepted is sent instead of `null`. Sending `null` would take the device's pushes away until its next call.

`recipient` holds:
- every dirty key of the record: `email`, `country`, `language`, `timezone` and `notification_preference` as stored, `metadata` with its dirty keys, and `tags` with its dirty keys (a removed tag as `null`);
- with `fetchLocaleAndTimezone` on, the device's `language`, `country` and `timezone` for each of the three whose record value is unset or `""`, on **every** `PUT`. A value the device can't detect is left out, never sent as `""`: the backend reads `""` as "clear". When the app cleared the field (`""`, dirty) and the device has no value, `""` is sent once.
- Device locale:
  - Android reads the first entry of `LocaleList.getDefault()` as a language tag, its region, and `TimeZone.getDefault().id`.
  - iOS reads `Locale.preferredLanguages.first`, the region of `Locale.current`, and `TimeZone.current.identifier`.
  - The values are sent raw: the backend ignores a language, region or time zone it doesn't know.

## Sync

The brain keeps one record of what the backend should know, the **desired state**, and reconciles it with one idempotent `PUT`. In Django terms, it's a model instance that's edited and then `save()`d as a whole.

```
while the desired state differs from what was accepted, the last PUT is unconfirmed, or a check-in is due:
    snapshot = desired state with revision + 1      (persisted before sending, marking the PUT unconfirmed)
    PUT it, retrying transient failures with the same revision
    2xx  → record it as accepted, clear the dirty marks it carried and the unconfirmed mark
           (201 for an installation accepted before: mark the whole record dirty and continue)
    409  → take the answered revision, continue (the next snapshot is + 1)
    400  → Refusals
    401/403 → Identity; without an identity error_code, access_denied and the catch-up
    404  → as below
    3xx  → request_refused; stop until the next initialize
    else → schedule the catch-up and stop
```

**Revision:**
- Every new snapshot (a change, a check-in, the resend after a `201`) gets the stored revision + 1, and is persisted before it's sent.
- Only a retry of the same snapshot sends the same revision again.

**Accepted:**
- On a `2xx`, the snapshot's values become the last accepted values.
- A dirty mark is cleared only if the key hasn't been set, removed or marked dirty again since the snapshot was taken. That's a counter per mark, not a comparison of values: a `login` from anonymous that marks the whole record again while a `PUT` is in flight must survive that `PUT`'s answer, even though no value changed.
- The first `2xx` marks the installation as accepted, which lets events be sent under it.

**Unconfirmed:** the backend may have stored a `PUT` whose answer never arrived, so the last accepted values aren't always where the backend holds the device. A logout whose answers were all lost may have moved it to a new anonymous recipient while the device still has the user as accepted.
- The snapshot's saved update marks the `PUT` unconfirmed, before it's sent. Only a `2xx` clears the mark. A `400` stores nothing, so it puts back the mark as it was before the snapshot: set only if an earlier `PUT` was unconfirmed. A `409` or `404` leaves it, since neither says where an earlier unanswered attempt left the device, and so does anything that schedules the catch-up.
- While the mark is set, the loop sends the desired state as if it differed from what was accepted. So a `login` back to the accepted user after a lost `logout` is sent, and the device returns to that user's recipient.
- A new installation (a `404`'s, or a deletion's) starts without the mark.

**A `201` for an installation accepted before** means the backend recreated it (it was deleted on the dashboard). The whole record is marked dirty and sent again.

**`404`:** the installation exists with another secret: damaged state, or someone who read the id in a log created it first.
- The brain starts a new installation, at most once per `initialize`:
  - a new id, secret and revision, never accepted, with no last accepted values;
  - the desired state is kept and the whole record is marked dirty;
  - queued events stamped with the old id are removed.
- A second `404` before the next `initialize` is reported as `setup_error` (a wrong `baseUrl`, or a backend without the endpoint), and the loop stops until the next `initialize`.
- The bound lives in memory, so a relaunch's `initialize` allows one new installation again.

**When the loop runs:**
- Changes made together become one request. The loop starts after the calling thread's current turn: posted to the end of the main queue or main looper. Operations never suspend, so `initialize(...)` followed by `login("X")` in one turn, also as native `await`s, sends one `PUT`, not an anonymous one followed by a move. A framework call that crosses a channel is a turn of its own, so there only the user passed to `initialize` is sure to go in the first `PUT`.
- **The first `PUT` of a process waits for the token** (up to 15 s) when permission is already granted. Then the first call of an app whose devices were imported from another provider can claim its imported device.
- **Check-in:** once per process, at its first foreground, the brain sends even if nothing changed, because the dashboard uses `last_seen_at` to tell which devices are in use.
  - Android: the process's first `ProcessLifecycleOwner` `ON_START`; an observer added after the start gets it replayed. Never `initialize` itself, because an FCM message starts the process, and with it `Application.onCreate`, for every push.
  - iOS: `initialize`, unless `applicationState == .background`; then the first `willEnterForegroundNotification`.
- A background start sends real changes only.
- **After a deletion** the new installation waits: nothing is sent until the next foreground, or until the state has something from the app to send (a user, a dirty record entry or device properties, also from a call held during the deletion), whichever comes first. A call that changes nothing, such as an `initialize` passing what the device already has, doesn't end the wait. The flag is in the state file, so a background start after a relaunch keeps waiting too.
- Later foregrounds read the device facts and locale again, and send only when they, the device properties or a dirty key differ from what was accepted.

**Transient failures:**
- **In the call:** each attempt times out after **20 s**. A network error, a timeout, a 502, 503 or 504 is retried after **0.5 s** and again after **2 s**, with the same revision. Every `PUT` is idempotent, so a retry can't create a duplicate.
- **Catch-up:** when the call still fails, the loop stops and one catch-up timer is scheduled.
  - A `429` waits its `Retry-After`.
  - Unreachable, a timeout or a 5xx waits **30 s**, doubling with each failure in a row up to **15 minutes**.
  - A newer failure replaces the timer, and an accepted `PUT` cancels it and resets the doubling.
  - The timer lives in memory.
- **`Retry-After`** is whole seconds. A missing or unreadable value means **60 s**, and the value is kept within **1 s** and **1 hour**.
- **Rate-limit budgets:** two, `registration` (the `PUT` and the delete) and `events` (both events endpoints).
  - A `429` pauses its budget for the wait. While paused, that budget's requests fail as rate limited with the remaining wait (at least 1 s), without being sent.
  - The other budget is unaffected.
  - A shorter wait never cuts a longer one short.
  - A pause ends at its deadline: at the deadline itself the budget is open again. The timers that wait for it fire at the deadline too.
- **One write at a time**, in order, across the HTTP call: a snapshot is never taken while another `PUT` is in flight.
- **Redirects are never followed**, so the secret and the identity token only ever go to the configured host. A `3xx` answer to a `PUT` is reported as `request_refused` and stops the loop until the next `initialize`; for an events batch it counts as *anything else* (the batch is kept).

## Deleting the recipient

The backend deletes the recipient the installation is on **in the backend**. So the device must be on the user being deleted when the delete arrives, and nothing may reach the backend under the installation after it (a late `PUT` would make the installation again, or move it to another user who'd be deleted instead). While a deletion is pending, each run of the loop does this before anything else, and sends no other `PUT`, no check-in included:

1. **The stored user is no longer the deletion's user** (the backend refused the login and the user reverted, *Refusals*): the deletion is `refused`.
2. **Finishing `PUT`.** When the backend may hold the device on someone else, the desired state is sent first, as any snapshot, with the usual answers. That's when the deletion's user is signed in and isn't the last accepted user (a login not sent yet, or an installation never accepted), or when the deletion's user is anonymous and the last accepted user isn't (a logout not sent yet), or when the last `PUT` is unconfirmed (*Unconfirmed*: a lost logout may have left the device on a new anonymous recipient, which the delete would erase instead, answering `204`). A `PUT` that stops the loop makes the deletion `refused`; one that schedules the catch-up leaves it `pending`.
3. **The delete:** first the retrying sender's round in flight, if any, gets its answer, so no events batch arrives after the delete. Then `POST sdk/v1/installations/<installation id>/delete-recipient/` with `{"application_id", "installation_secret"}` and nothing else. For a signed-in user it carries `Authorization: Bearer <token>`, got as for a `PUT` (*Identity*). It's on the `registration` budget, with the `PUT`'s timeout and in-call retries.

| Answer to the delete | What happens |
|---|---|
| `204`, or `404` (also what a retry of a delete that went through gets) | `deleted`. The queue is emptied, then the device forgets the user (*`deleteRecipient()`*). In that order, an app killed in between still has the deletion pending: the next launch sends it again, gets a `404`, and empties the queue again. A reset that can't be saved works the same way: it's reported as `storage_error` and holds in memory, while the file keeps the pending deletion, which stops events and `PUT`s under the old installation and is finished at the next launch. The answer is still `deleted`, since the backend did delete the recipient. The `404` doesn't count against the bound on new installations. |
| `401 identity_token_expired`, `identity_token_required`, `identity_token_invalid` | The provider is asked once and the delete sent again, as for a `PUT`. A second refusal, or no token, is `refused` with `identity_setup_error`; a provider that fails leaves it `pending` for the catch-up. |
| `403 identity_mismatch` | `refused` with `identity_mismatch`. |
| `403 identity_verification_required` | `refused` with `identity_verification_required`: the user has an external id and the application doesn't verify identities, so nothing proves the caller is that user. |
| `400 application_id`; another `400` or a `3xx` | `refused` with `invalid_application`; `request_refused`. |
| A `401` or `403` without an identity `error_code`, a `429`, a network error, a timeout, a 5xx or anything else | `pending`, reported like the same answer to a `PUT`, and sent again by the catch-up. |

- `refused` drops the pending deletion. The user and their data stay as they were, and the held calls are applied. It's only answered once the drop is saved: a drop that can't be saved (`storage_error`) would leave the deletion pending in the file, to be sent after a relaunch although the app heard `refused`. So the deletion stays pending, the answer is `pending`, the calls stay held, and the catch-up tries again, also while the refusal stopped the sync.
- A deletion restarts a stopped sync, as `initialize` does.
- While it's pending, no events are sent: the retrying sender skips its rounds, and the one-shot reporters only queue (`spec/event-queue.md`). After `refused` they're sent as usual; after `deleted` they're gone with the queue.
- A one-shot report that read the state before the deletion was saved can still be on its way when the delete goes out; on iOS it runs in the extension, another process, so nothing can wait for it. That race is accepted: the backend locks the installation's row for both requests, so the batch is stored before the delete (and deleted with the recipient) or answered `400` after it and dropped. An events request never creates or moves an installation.

## Refusals

A `400` blocks nothing for good. One `PUT` carries everything, so a refused field would otherwise block the token, the permission and the check-in.

| `400` keyed by | What happens |
|---|---|
| a field under `recipient` that the snapshot carried, or `device_properties` | Reported as `field_refused`, naming the field. That field's dirty entries (or the device properties) are removed from the desired state, unless the app set them again while the request was in flight, and the loop sends again right away. Device properties that were already `{}` can't be removed: when nothing else in the refusal changes the next request, the loop stops until the next `initialize`. |
| `recipient`, naming no field the snapshot carried | Reported as `field_refused` once for every recipient field the snapshot carried, as possibly wrong; nothing is removed. Then handled as *any other*. |
| `external_id` | Reported as `external_id_refused`. The external id reverts to the last accepted one, so the login is refused and the device never falls back to anonymous. The revert is a user change like `login`'s: the record is cleared, because what was set since belongs to the refused user and must not reach the previous user's recipient. If the app changed the user again while the request was in flight, nothing is reverted. The loop goes on with whatever else differs from what was accepted. A refused user that is also the last accepted one can't be reverted: when nothing else in the refusal changes the next request, the loop stops until the next `login`, `logout` or `initialize`, rather than sending the same request again. |
| `application_id` | Reported as `invalid_application`, a configuration error. The loop stops until the next `initialize`. |
| anything else | Reported as `request_refused`, an SDK bug. The loop stops until the next `initialize`. |

## Identity

Only applications with identity verification on refuse a call for identity; with it off, the backend ignores the header.

**Tokens:**
- A token comes from `login(externalId, identityToken)` or from the configuration's `identityTokenProvider`.
- It lives in memory only and is never logged or reported: it's a short-lived bearer credential.
- The brain sends the token it holds for the current user. With none, it asks the provider before a signed-in user's `PUT`; with no provider, it sends no header.

**Answers** (`{"error", "error_code"}`):

| Answer | What happens |
|---|---|
| `401 identity_token_expired` or `identity_token_required` | The held token is dropped, the provider is asked once, and the same snapshot is sent again. A second refusal is a setup error (below), and so is a provider that has no token this time, since sending without one would be refused again. |
| `401 identity_token_required` with no provider | Reported as `identity_setup_error`: the app turned on identity verification without giving a provider, which check-ins after a relaunch need. |
| `401 identity_token_invalid` | The provider is asked once and the snapshot sent again. A second `identity_token_invalid` is a setup error. |
| `403 identity_mismatch` | Reported as `identity_mismatch`, the app's error: the token is for another user. Not retried. |

- A `401` or `403` without one of these `error_code`s comes from something in between, such as a proxy or firewall: reported as `access_denied`, never handled as identity (the held token is kept), and sent again by the catch-up.
- A provider that fails, by throwing or not answering in time, isn't a setup error by itself: it may have a token later. A throw is reported as `identity_setup_error` naming only the error's type, since its message can hold the app's credentials. Before the first send, the request goes without a token; after an identity refusal, the catch-up asks the provider again later. Only a provider that answers with no token after a refusal stops the loop.
- A setup error is reported as `identity_setup_error`, and the loop stops until the next `login`, `logout` or `initialize`. A logout needs no token, so it always restarts it.
- A refusal of a request sent before a later `login`, `logout` or `initialize` neither reports nor stops anything (a `logout` while anonymous changes nothing, so it doesn't count): that call's own sync sends again, with its token. Every stop works this way.
- A switch from `Y` to `X` needs only `X`'s token, and a logout needs none.

## Event sending

The queue's format and its one-shot senders (`EventSender`, `EventReporter`) are in `spec/event-queue.md`. The brain's retrying sender, `QueuedEventSender`, sends everything that waits in the queue.

**Rounds:**
- A round runs:
  - after every run of the sync loop, also a failed one and one that had nothing to send. Every change, foreground, `askForPermission` and catch-up starts a run of the loop, and requests made in one turn start one run, so the foreground that `initialize` handles adds no round of its own;
  - when the events' rate-limit wait has passed.
- One round runs at a time. A request for a round while one runs gives exactly one more round after it.

**In a round:**
- Without an accepted installation, nothing is sent and the events wait.
- Events stamped with another installation are removed unsent. Unstamped events go under the current installation.
- Per endpoint, notifications first, batches of at most **100**, oldest first. Each request has the `PUT`'s 20 s timeout and in-call retries (a network error, a timeout, a 502, 503 or 504, after 0.5 s and 2 s); sending a batch twice is harmless.
- A `2xx` or a `400` removes the batch.
- Anything else keeps it and stops that endpoint for the round, while the other endpoint is still sent.
- A `429` keeps the events (they're never dropped for it) and schedules one more round after `Retry-After`. There's one such timer, and a newer wait replaces it.

**Device events** go into the queue like the native ones:
- **`app_launched` and `app_resumed`**: at each foreground start of the app: Android `ProcessLifecycleOwner` `ON_START`; iOS at `initialize` unless launched in the background, then on `willEnterForegroundNotification`. Never on `didBecomeActive`, which also follows the permission dialog and Notification Center.
  - The process's first foreground is `app_launched`, and every later one `app_resumed`. The mark lives in memory, so a new process launches again.
  - A late `initialize` still sees the first foreground (Android replays `ON_START`, iOS counts `initialize` in the foreground), and a process started in the background, by a push for example, sends `app_launched` once it first comes to the foreground.
  - The SDKs don't send `app_opened`, which the backend still accepts from older SDKs.
- **Permission:**
  - Whenever the device facts are read, the permission is compared with the last one stored.
  - A difference queues `permission_granted`, `permission_provisional` or `permission_denied`, and then stores the new status. `notDetermined` is stored but never reported.
  - The first reading counts as a change, and so does the first reading after a new installation.
  - Android tells `notDetermined` from `denied` with its marker files (`docs/internal/design/native-brain.md` section 8).
- **`token_refreshed`**: queued once when a `PUT` is accepted whose token is non-null and differs from the last accepted non-null token. A first token isn't a refresh, and a refresh whose `PUT` failed is reported when its retry is accepted.

## Errors

Errors go to the platform log (tag `plingbuddy` on Android, `os_log` subsystem `dk.zaur.plingbuddy` on iOS) and to the error listener. The bridge turns them into `error` events.

Each error has:
- `code`;
- `message`: English, for developers;
- `field` (optional): the field it concerns, by its API name: `externalId`, `email`, `country`, `language`, `timezone`, `notificationPreference`, `metadata`, `tags`, `deviceProperties`, `identityToken`, `baseUrl` or `applicationId`. A field the API doesn't have, such as `provider` in a `request_refused`, goes by the backend's name;
- `transient`: true when it will pass by itself and the SDK retries it.

A reported error never carries a credential: no URL, installation id, secret, push token or identity token. Platform errors, whose messages usually include the URL, are wrapped before they're reported. Request and response bodies and headers are never written to the platform log, at any level.

| `code` | `transient` | When |
|---|---|---|
| `not_initialized` | false | An operation before the first `initialize`. |
| `invalid_argument` | false | The app passed data that breaks a data rule; `field` names it. |
| `unsupported_platform` | false | Framework SDKs only: a platform without a native SDK (web, desktop). |
| `unreachable` | true | No network, or a timeout. |
| `server_error` | true | A 5xx, or another answer the spec doesn't name. |
| `access_denied` | true | A `401` or `403` without an identity `error_code`, which comes from something between the device and the service, such as a proxy or firewall. The catch-up sends again. Transient because the app can't fix the user's network, and each catch-up would report it again. |
| `rate_limited` | true | A 429. |
| `invalid_application` | false | The backend doesn't know the application id. |
| `field_refused` | false | The backend refused a field. When the refusal named a field the `PUT` carried, it was dropped; otherwise it's only named as possibly wrong (*Refusals*). |
| `external_id_refused` | false | The backend refused the external id; the user reverted. |
| `request_refused` | false | Any other 400; the sync stops until the next `initialize`. |
| `setup_error` | false | A second `404` before the next `initialize`. |
| `identity_setup_error` | false | Identity tokens keep being refused, or none can be had (*Identity*). |
| `identity_mismatch` | false | The identity token is for another user. |
| `identity_verification_required` | false | `deleteRecipient` for a signed-in user, while the application doesn't verify identities. The app's backend has to erase the user another way. |
| `storage_error` | false | The state file can't be written, or a corrupt one was set aside. |
| `permission_error` | false | The platform failed while prompting or reading the token. |

## Platform hooks

For native apps and framework wrappers that own these callbacks:

| Platform | Hook | Called from |
|---|---|---|
| iOS | `didRegisterForRemoteNotifications(deviceToken:)`, `didFailToRegisterForRemoteNotifications(error:)` | The app delegate's APNs callbacks. There's no swizzling. |
| iOS | `handleWillPresent(...)`, `handleDidReceive(...)` | An app or wrapper that owns the `UNUserNotificationCenter` delegate. Each answers true when it handled the service's notification and called the completion handler, and false otherwise. |
| iOS | `installNotificationDelegate(leavingAlone:)` | A wrapper at launch, before `initialize`, so a tap that launched the app reaches the SDK. Installs the SDK's notification delegate now; a delegate for which `leavingAlone` answers true (one that passes the calls on by itself, like Flutter's app delegate) is left in place, now and at `initialize`, and the wrapper answers through `handleWillPresent`/`handleDidReceive`. |
| iOS | `PlingBuddyNotificationService` | The app's Notification Service Extension, in the `PlingBuddyExtension` module. |
| Android | `PlingBuddyMessaging.handleMessage(context, message)` | An app with its own `FirebaseMessagingService`. Answers false for another sender's message. |
| Android | `PlingBuddy.handleIntent(context, intent)` | Wrappers whose activity gets the launch intent: when it attaches and from `onNewIntent`. Reports the tap's `opened`, skips `FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY` and an intent the SDK didn't make (the launch activity is exported, so any app can start it with a made-up id; the SDK's tap intents carry a per-install key other apps can't read), and removes the extras so the tap isn't reported twice. |
