# Where today's Dart tests go

A working note for the native brain migration (`native-brain.md`). Phase 3 deletes the Dart brain and its tests. Before it does, each rule the Dart tests assert must be covered by a conformance scenario (`spec/conformance/scenarios/<file>.json`), by a native test of either SDK, or be marked dropped because the old API is gone. Phase 3 checks this list, adds what's missing, and deletes this file in the same part.

## By test file

| Dart tests | Where the rule goes |
|---|---|
| `plingbuddy_method_channel_test.dart` (the twelve channel methods) | Dropped with the old channel. Phase 3's translation test covers the new one. |
| `device_locale_test.dart`: `usableLocaleAndTimezone` filtering | Dropped: the backend ignores unknown values (`native-brain.md` 8). Blank detected values are still left out: `recipient-data` *a-device-without-a-region-sends-no-country*, plus a native test that a blank or whitespace language or time zone isn't sent. |
| `state_store_test.dart`: load, cache, clear | Native tests of `StateStore` (the file, atomic writes, corrupt and unreadable files, the anchor). |
| `state_store_test.dart`: scope | `scope` (all three). |
| `common_test.dart`: `normalizedBaseUrl` | `payload` *a-base-url-path-prefix-is-kept*, `scope` *a-trailing-slash-is-the-same-scope*. |
| `common_test.dart`: success statuses, error bodies | Native `BackendClient` tests: 200/201/204 succeed, a non-JSON error body is handled, a network error carries no status. |
| `common_test.dart`: `retryAfterFrom` | `catch-up` (the seven Retry-After scenarios). |
| `common_test.dart`: `uuidFromResponse`, exception helpers | Dropped with the old API. |
| `backend_client_test.dart`: in-call retries and timeouts | `revisions` *a-transient-failure-is-retried-with-the-same-revision*, *a-request-that-never-answers-times-out-after-20-seconds*. Native test: 400, 404 and 500 aren't retried in the call. |
| `backend_client_test.dart`: non-idempotent requests | Dropped: every write is idempotent now. |
| `backend_client_test.dart`: rate-limit budgets | `catch-up` *a-rate-limited-put-does-not-pause-events*, `events` *rate-limited-events-wait-and-are-never-dropped*. Native test: a shorter wait never cuts a longer one short, and a paused request reports at least 1 s. |
| `events_test.dart`: `occurredAt` | Native tests on both SDKs: milliseconds, negative and half-hour offsets, `Z` at UTC. |
| `events_test.dart`: `EventService` batches, endpoints, drops, kept batches, 429 | `events` (all). Native test: an events batch is retried in the call after a 503. |
| `events_test.dart`: reading the subscription after the snapshot | Dropped: stamps are installations, and only an accepted one is stamped. |
| `device_events_test.dart`: `app_opened` | `device-events` *the-app-opening-is-reported-at-each-foreground*, *a-background-launch-is-not-an-opening*. |
| `device_events_test.dart`: permission readings | `device-events` (the permission scenarios). Native test: two readings at once report a change once, and a change that couldn't be queued is tried again. |
| `device_events_test.dart`: `token_refreshed` | `device-events` (the three token scenarios). |
| `recipients_test.dart`: `RecipientData` payload, country | `recipient-data` *the-country-is-upper-cased*, `validation` (country). |
| `recipients_test.dart`: `withDeviceLocale` | `recipient-data` (the locale scenarios). |
| `recipients_test.dart`: register, update, claim, re-register | Dropped with the old API. |
| `subscriptions_test.dart`: platform names, version cuts, unsubscribed without a token, device properties | `payload`, `check-in` *a-denied-permission-sends-no-token*, `recipient-data` *device-properties-are-sent-in-full-on-every-put*. |
| `subscriptions_test.dart`: environment and `apnsEnvironmentFor` | `payload` (the iOS scenarios). |
| `subscriptions_test.dart`: `isUpToDate` | `check-in` *the-check-in-happens-once-per-process*, *a-later-foreground-picks-up-a-permission-granted-in-settings*. |
| `subscriptions_test.dart`: register, update, move, recovery | Dropped with the old API. |
| `plingbuddy_test.dart` `init` | `anonymous`, `check-in`, `payload`, `scope`, `refusals`. |
| `plingbuddy_test.dart` `askForPermission` | `device-events` *ask-for-permission-reports-the-answer-and-sends-the-token*, *a-denied-prompt-answers-false*; `validation` *operations-before-initialize-keep-nothing*. Settings texts: the bridge test. Two calls at once share one prompt: native test. |
| `plingbuddy_test.dart` APNs environment, subscription data, device locale | `payload`, `recipient-data`. |
| `plingbuddy_test.dart` switching users | `users`, `anonymous` *login-from-anonymous-resends-the-record*, `concurrency`. Failed switches, pending logouts and claims are dropped with the old API. |
| `plingbuddy_test.dart` state shared with the native side | Dropped (`shareState` goes). Native tests: the extension and the messaging service read the state file. |
| `plingbuddy_test.dart` queued events | `events`. Native test: a failing queue is reported and doesn't stop later rounds. |
| `plingbuddy_test.dart` device events | `device-events`. iOS native test: delivered notifications are queued as `displayed`. |
| `plingbuddy_test.dart` foreground notifications | Native tests: the configuration's `showNotificationsInForeground` reaches the messaging service and the delegate. |
| `plingbuddy_test.dart` catching up failed writes | `catch-up`, `refusals`. Dispose cases are dropped: the native brain has no teardown. |
| `plingbuddy_test.dart` `getToken` | Native test of `pushToken`, including a failing token source. |
| `plingbuddy_test.dart` app resume | `check-in`, `device-events`. |
| Unsupported platforms | Phase 3's Flutter translation test. |
