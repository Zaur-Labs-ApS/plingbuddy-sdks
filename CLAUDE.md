# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository layout

Client SDKs for PlingBuddy, the notification service hosted by Zaur Labs, one directory per platform or framework. `README.md` is the overview and `LICENSE` is MIT (Zaur Labs ApS).

The brain lives in the native SDKs (`docs/design/native-brain.md`): `spec/` holds the shared API, bridge and event queue specs and the conformance scenarios, `android/` the Android SDK, and `ios/` the iOS SDK, whose Swift package manifest is the root `Package.swift` (each with its own `CLAUDE.md` and `README.md`). `flutter/` is the PlingBuddy Flutter SDK, the Flutter plugin `plingbuddy`, a translation layer over them:
- Dart in `lib/` (public API in `plingbuddy.dart`, types in `lib/src/`), forwarding each call to the native `Bridge`.
- The channel to the Android SDK in `android/`, and to the iOS SDK in `ios/` (CocoaPods only for now; the plugin's sources stay in SPM's layout, `ios/plingbuddy/Sources/plingbuddy/`).
- The example app in `example/`, which wires the SDKs in from this repository.

The plugin has its own `README.md` (user docs, including the privacy disclosures) and `CLAUDE.md` (commands and architecture).

## The backend

PlingBuddy is a notification service that Zaur Labs hosts for applications; "the backend" below is its Django code. App owners don't run it: they get an application id from Zaur Labs, and user-facing docs must say so.

It runs in two environments: production at `https://app.plingbuddy.com/`, the SDKs' default, and staging at `https://staging.plingbuddy.com/`. In user-facing docs, apps leave out `baseUrl` for production and pass the SDK's staging constant (`PlingBuddy.stagingUrl`, `STAGING_URL` in Kotlin) for staging; docs use those, not other URLs.

Its code lives in the sibling repo `../plingbuddy`, which has its own `CLAUDE.md`. It's a Django 6 / DRF app on Python 3.14. For SDK work it runs locally in Docker (`docker compose up`), with Postgres 18 and Redis, serving on `:8000`.

When an SDK change touches a payload or path, check the backend's `src/subscriptions/api/v1/sdk/` (serializers, views) and `src/subscriptions/models.py`, or for events `src/events/api/v1/sdk/` and `src/events/models.py`. Its OpenAPI schema is served at `/sdk/v1/schema/`, with Swagger UI at `/sdk/v1/docs/`.

Change the backend from its own session. A personal, gitignored `.claude/settings.local.json` can add `../plingbuddy` as an additional directory and deny `Edit` on it, plus `Read`/`Edit` of its `.env` files. That's local setup, not part of the repo, so don't count on it being there.

Data is nested as organization → application → recipient (a person) → subscription (a device). Each application has one connection per provider, `apple` (APNs) or `firebase` (FCM).

### SDK API contract

This is the behaviour of the backend's `main` plus the **Unreleased** entries in its `SDK_CHANGELOG.md`, which lists every SDK API change and what an SDK has to do about it; the SDKs already follow those entries. Read it before changing a payload. All SDK endpoints are under `/sdk/v1/` and take JSON:

| Endpoint | Fields | Answer |
|---|---|---|
| `POST subscriptions/recipients/register/` | `application_id`, `external_id`, `email`, `country` (ISO code), `language`, `timezone`, `metadata` | 201 `{"uuid"}`, also when the `external_id` already exists |
| `PUT subscriptions/recipients/<uuid>/update_info/` | same as register | 204, no body |
| `POST subscriptions/register/` | `application_id`, `recipient_id`, `provider`, `provider_token`, `provider_data`, `environment`, `is_subscribed`, `app_version`, `operating_system`, `operating_system_version`, `device_properties` | 201 `{"uuid"}` new, 200 `{"uuid"}` when the token already exists |
| `PUT subscriptions/<uuid>/update_info/` | register fields except `recipient_id` and `provider` | 204, no body |
| `POST events/notifications/` | `application_id`, `subscription_id`, `events`: 1–100 of `notification_id`, `event_type` (`received`, `displayed`, `suppressed`, `opened`, `dismissed`), `occurred_at`, optional `reason` (at most 100 characters) | 204, no body |
| `POST events/devices/` | `application_id`, `subscription_id`, `events`: 1–100 of `event_type` (`permission_granted`, `permission_provisional`, `permission_denied`, `app_opened`, `token_refreshed`), `occurred_at` | 204, no body |

- **No authentication.** The `application_id` in the body plus the uuid in the path act as the credential.
  - An `application_id` that doesn't exist fails serializer validation: 400 keyed `application_id`, before any lookup.
  - An existing application with an unknown uuid, or a uuid belonging to another application, is a 404.
  - Subscription register with an unknown or foreign `recipient_id` is a 400 `{"recipient_id": ["Recipient not found."]}`.
  - So an SDK can tell a wrong application id from a missing record, but not a deleted record from another application's.
- **Recipient register** is idempotent only with an `external_id`: the same one returns the existing recipient's uuid with 201, and the sent fields are ignored. Only an update changes them.
  - So when a known user signs in on a new device, their `RecipientData` reaches the backend only with the next `init()`, which updates.
  - Without an `external_id`, every call creates a new recipient, so SDKs must store the returned uuid and update from then on.
  - The SDK also accepts 200 from both register endpoints.
- **Subscription register** with a token already known in the application moves that subscription to the given `recipient_id`, updates it, and returns 200, also when two registers of the token arrive at the same moment. Tokens are unique per application, enforced by the database. That's the only way to move a device to another recipient. The update endpoint silently ignores `recipient_id` and `provider`, because DRF drops fields a serializer doesn't declare.
- **`environment`** is the APNs environment the token was issued in, `sandbox` or `production`.
  - Register requires it for `apple` and refuses it for `firebase`; both, and any other value, are a 400 keyed `environment`.
  - Update may leave it out to keep the stored value. If sent, the same rules apply, so an Apple subscription can't clear it.
  - An Apple connection is set up for one environment, and subscriptions in the other are skipped when sending.
  - Apple subscriptions from before the field existed were set to `sandbox`; the SDK's next update corrects them.
- **Updates:**
  - Only `country` and `provider_token` accept `null`, which clears them.
  - Every other field, including the JSON fields `metadata`, `device_properties` and `provider_data`, rejects `null` with a 400. Strings clear with `""`.
  - A dict is merged into a JSON field, so keys can't be removed; any other value replaces the field.
- **Subscription state:** `provider_token` may be `null`, which is what the SDKs send without permission. The backend sets `unsubscribed_at` when `is_subscribed` turns false and clears it when it turns true. Every subscription write also updates `last_seen_at`.
- **Conflicts:**
  - A token already used by another subscription in the application is refused on update with 400 `{"provider_token": "Provider token is invalid."}`, also when another request takes it at the same moment.
  - An `external_id` already used by another recipient is refused on update with 400 `{"error": ..., "error_code": "does_already_exist"}`, also when another request takes it at the same moment.
  - A blank `external_id` is never in use: `""` on update is accepted and clears it.
- **`language`** takes any language tag, in any case (`da`, `pt-BR`, `zh_Hans`). Only the language is stored, lowercased: `pt-BR` → `pt`. Withdrawn codes are mapped (`iw` → `he`, `in` → `id`, `tl` → `fil`), and `nb`, `nn` and `no` are kept as sent. A language the backend doesn't know (including `und`) is ignored, not refused: the call succeeds and the stored language is left as it was. `""` clears it, `null` is a 400. SDKs send the device language tag raw, without stripping or mapping it.
- **`country`** is an upper-case ISO 3166-1 alpha-2 code. Unlike `language`, an unknown code fails the whole call with a 400, so SDKs send a detected region only when it's two letters.
- **Events** are history only; a subscription's current state still goes through `update_info`. Both endpoints are optional: an SDK that never calls them keeps working.
  - A batch belongs to one subscription. `occurred_at` is ISO 8601 with a timezone and is stored as given, so it's the device's time when it happened, not when it was sent.
  - `204` means stored, but events for a notification that wasn't sent to this subscription (another device's, or an unknown id) are left out silently.
  - `400 {"subscription_id": ["Subscription not found."]}` for an unknown, foreign or malformed subscription, and `400 {"events": [...]}` for an empty batch, more than 100, or a malformed event. Nothing in the batch is stored, and sending it again gets the same answer, so SDKs drop it. On a network error or a 5xx they keep it and try again.
  - Sending an event twice is harmless: the backend counts notifications, not events.
- **Rate limits:** every endpoint can answer `429 {"detail": …}` with `Retry-After` in whole seconds, and nothing in a refused call is stored.
  - Currently, per minute: 1200 per client IP (per /64 for IPv6) on every endpoint, 60 per `subscription_id` on both events endpoints together, and 30 per `{id}` on each `update_info`. Register is limited per IP only.
  - The numbers may change, so SDKs don't hard-code them. They keep the events or the pending write, wait at least `Retry-After`, then send again, and never drop events for a 429.
- **Sending:** the dashboard saves *campaigns*, which a background worker sends, to every reachable subscribed device or, for a test campaign, to the application's test devices. *Send test now* sends one to the ticked test devices right away; test devices are added from a device's recipient page. There's no API for apps to send yet.

### Push payloads

Built in the backend's `src/applications/providers.py`. Every notification carries a `notification_id`, a UUID: the backend's `Notification` row, one per campaign and subscription, which notification events name. Delivery is at least once, because the backend retries a send whose outcome it didn't hear back, so the same id can arrive twice and must count as one notification.

- **FCM (Android)** sends data-only messages, with no `notification` or `apns` block, so Android shows nothing by itself and the SDK builds the notification.
  - `data` holds strings: `title`, `body`, `notification_id`, and `image`, a URL, when one is set. The provider supports `image`, but campaigns have no image field yet, so nothing sends one.
  - It's sent with `android.priority = "high"` and `collapse_key = notification_id`, and FCM's default TTL of 4 weeks.
- **APNs (iOS)** sends an alert push: `aps.alert` with `title` and `body`, plus `"mutable-content": 1`.
  - `notification_id` is a top-level key next to `aps`.
  - The `apns-id` and `apns-collapse-id` headers are the same id, and the push expires after 4 weeks.
  - There's no image.

## CI

`.github/workflows/unittests.yml` has a `Changes` job and three test jobs:
- Flutter: analyze, plus the Dart tests for the plugin and the example app.
- Android: the Android SDK's Robolectric tests (conformance scenarios included) and a build of its example, from `android/`; then the Flutter plugin's tests through the Flutter example's composite build.
- iOS: on the newest available iOS runtime's first iPhone by name, booted first and with parallel testing off (xcodebuild's own clone of the simulator has hung without booting):
  - the root Swift package's tests (conformance scenarios included), and builds of both products, `PlingBuddyExtension` with `APPLICATION_EXTENSION_API_ONLY`;
  - the Flutter plugin's `RunnerTests`, built with CocoaPods through the Flutter example, which takes the SDK pods from `ios/`.

They run on Blacksmith runners (`blacksmith-*` labels): Ubuntu 24.04 for Changes, Flutter and Android, macOS 26 for iOS.

When it runs:
- On every pull request to `main`, every push to `main`, and manually (`workflow_dispatch`).
- Flutter, Android, iOS and CodeRabbit are required checks on `main` (the "Require checks" ruleset). A workflow skipped by a `paths` filter never reports its checks and blocks the PR, so the workflow has no `paths` filter.
- Instead, `Changes` diffs the PR against its base (a push against `before`) and the test jobs run only when something changed that can affect them: under `flutter/`, `android/` or `ios/` other than Markdown, `Package.swift`, anything under `spec/` (its Markdown is the behaviour the tests check), or the workflow itself. Otherwise they're skipped, which a required check counts as passed.
- The test jobs also run when there's nothing to compare with (`workflow_dispatch`, a new branch, a lost `before`, act) or when `Changes` itself failed, so a broken check never lets a change through untested. Widen the pathspec in `Changes` (`git diff --quiet`, which matches paths without parsing names) when files outside those start affecting the tests.
- Accepted trade-off: a run cancelled before the test jobs start leaves them skipped, which the ruleset counts as passed, so a cancelled run can show green checks without tests. Re-run it before merging; don't fix it with a gate job or per-step skips.
- A new push to a PR cancels that PR's previous run; runs on `main` always finish, each in its own concurrency group. A shared group would let a newly queued run cancel a pending one, and a docs push that skips the tests would then leave the code push before it untested.

Settings and conventions:
- Permissions are `contents: read`, and each job has a `timeout-minutes`.
- Flutter is pinned via `FLUTTER_VERSION` (3.41.7, matching the plugin's `flutter: '>=3.41.0'` constraint). Steps run in `flutter/` by default; the native SDK steps set their own `working-directory` (`android/`, or the repo root for the Swift package), and `Changes` runs from the repo root so its pathspecs name repo paths.
- Actions are pinned by commit SHA with the version in a trailing comment; keep that style when bumping.
- The Linux jobs check out with `useblacksmith/checkout` (Blacksmith's fork of `actions/checkout`, with a git cache on its runners), iOS with `actions/checkout`. Every checkout sets `persist-credentials: false`, since no job runs authenticated git commands.

The Flutter and Android jobs can run locally with [act](https://github.com/nektos/act). `.actrc` (gitignored, in the main checkout) sets the amd64 container architecture and a pinned `catthehacker/ubuntu` image, which `-P` has to map to the `blacksmith-*-ubuntu-2404` labels; in a worktree, pass the same settings as flags.
- `act` only uses the local files for `actions/checkout`. `useblacksmith/checkout` really fetches the commit from GitHub, which fails for commits that aren't pushed ("not our ref").
- For those, copy the tracked and new files somewhere else (`git ls-files -co --exclude-standard -z | rsync -a --from0 --files-from=- ./ <copy>/`) and run `act workflow_dispatch -j <job> --bind` there, with `--local-repository useblacksmith/checkout@<pinned sha>=<dir>` pointing at a local action whose one step does nothing. `--bind` mounts the copy as the workspace, so the container's builds can't overwrite this checkout's `local.properties` or build output. The iOS job can't run under act. `actionlint` checks the workflow file; it doesn't know the `blacksmith-*` labels, so run it with `-ignore 'label "blacksmith-.*" is unknown'`.

## Claude Code settings

`.claude/settings.json` enables the Bash sandbox and has no hooks. Its network proxy refuses SSH to GitHub, so `git push` has to run outside the sandbox.

## Kept out of git

`.gitignore` excludes:
- APNs keys and certificates (`*.p8`, `*.p12`, `*.cer`, `*.mobileprovision`).
- Firebase config (`google-services.json`, `GoogleService-Info.plist`).
- Android signing files.
- `.env` and `.env.*`, except `.env.example`, which can be committed.

The example apps need these locally to get real push tokens, but never commit them. `.claude/settings.local.json` and `.claude/worktrees/` are ignored too.
