# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository layout

Client SDKs for the notification backend, one directory per platform or framework. `README.md` is the overview and `LICENSE` is MIT (Zaur Labs ApS).

Currently only `flutter/notification_backend/` exists, a Flutter plugin:
- Dart in `lib/` (public API in `notification_backend.dart`, internals in `lib/src/`).
- Android in `android/`.
- iOS in `ios/`: a Swift package in `ios/notification_backend/` (`Package.swift`, sources in `Sources/notification_backend/`) and `ios/notification_backend.podspec` building the same files.
- The example app in `example/`.

The plugin has its own `README.md` (user docs, including the privacy disclosures) and `CLAUDE.md` (commands and architecture).

## The backend

The backend is a notification service that Zaur Labs hosts for applications. App owners don't run it: they get an application id and the service URL from Zaur Labs, and user-facing docs must say so.

Its code lives in the sibling repo `../notification-backend`, which has its own `CLAUDE.md`. It's a Django 6 / DRF app on Python 3.14. For SDK work it runs locally in Docker (`docker compose up`), with Postgres 18 and Redis, serving on `:8000`.

When an SDK change touches a payload or path, check the backend's `src/subscriptions/api/v1/sdk/` (serializers, views) and `src/subscriptions/models.py`. Its OpenAPI schema is served at `/sdk/v1/schema/`, with Swagger UI at `/sdk/v1/docs/`.

Change the backend from its own session. A personal, gitignored `.claude/settings.local.json` can add `../notification-backend` as an additional directory and deny `Edit` on it, plus `Read`/`Edit` of its `.env` files. That's local setup, not part of the repo, so don't count on it being there.

Data is nested as organization → application → recipient (a person) → subscription (a device). Each application has one connection per provider, `apple` (APNs) or `firebase` (FCM).

### SDK API contract

This is the behaviour of the backend's `main` plus the **Unreleased** entries in its `SDK_CHANGELOG.md`, which lists every SDK API change and what an SDK has to do about it; the SDKs already follow those entries. Read it before changing a payload. All SDK endpoints are under `/sdk/v1/subscriptions/` and take JSON:

| Endpoint | Fields | Answer |
|---|---|---|
| `POST recipients/register/` | `application_id`, `external_id`, `email`, `country` (ISO code), `language`, `timezone`, `metadata` | 201 `{"uuid"}`, also when the `external_id` already exists |
| `PUT recipients/<uuid>/update_info/` | same as register | 204, no body |
| `POST register/` | `application_id`, `recipient_id`, `provider`, `provider_token`, `provider_data`, `environment`, `is_subscribed`, `app_version`, `operating_system`, `operating_system_version`, `device_properties` | 201 `{"uuid"}` new, 200 `{"uuid"}` when the token already exists |
| `PUT <uuid>/update_info/` | register fields except `recipient_id` and `provider` | 204, no body |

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
- **`language`** must be one of `en`, `da`, `sv`, `no`, `fi`, `de`, matching the SDKs' `Languages` enum.
- **Sending:** the backend only sends a test notification to a single subscription, from the dashboard. There's no API for apps to send yet.

## CI

`.github/workflows/unittests.yml` has three jobs:
- Flutter: analyze, plus the Dart tests for the plugin and the example app.
- Android: Robolectric unit tests via Gradle.
- iOS: XCTest on a simulator. It picks the newest available iOS runtime and the first iPhone on it by name. CI builds the iOS side with CocoaPods.

When it runs:
- On pull requests to `main`, on pushes to `main`, and manually (`workflow_dispatch`).
- PRs and pushes trigger it only when something under `flutter/` other than Markdown changes, or the workflow itself. If these jobs become required checks, a skipped run never reports them.
- A new push to a PR cancels that PR's previous run; runs on `main` always finish.

Settings and conventions:
- Permissions are `contents: read`, and each job has a `timeout-minutes`.
- Flutter is pinned via `FLUTTER_VERSION` (3.41.7, matching the plugin's `flutter: '>=3.41.0'` constraint), and all paths are relative to `flutter/notification_backend`.
- Actions are pinned by commit SHA with the version in a trailing comment; keep that style when bumping.
- Every `actions/checkout` step sets `persist-credentials: false`, since no job runs authenticated git commands.

The Flutter and Android jobs can run locally with [act](https://github.com/nektos/act). `.actrc` (gitignored, in the main checkout) sets the amd64 container architecture and a pinned `catthehacker/ubuntu` image; in a worktree, pass the same settings as flags. The iOS job can't run under act. `actionlint` checks the workflow file.

## Claude Code hooks

`.claude/hooks/guard-git-push.sh`, wired up in `.claude/settings.json` (which also enables the Bash sandbox), blocks `git push` everywhere except cloud sessions on a non-main branch without force.
- It matches any Bash command whose text contains `git` followed later by `push` as words. Even reading the hook by filename with `cat` (`guard-git-push.sh`) gets blocked; use the Read tool for it.
- The same goes for a commit message containing "push": write the message to a file and use `git commit -F <file>`.

## Kept out of git

`.gitignore` excludes:
- APNs keys and certificates (`*.p8`, `*.p12`, `*.cer`, `*.mobileprovision`).
- Firebase config (`google-services.json`, `GoogleService-Info.plist`).
- Android signing files.
- `.env` and `.env.*`, except `.env.example`, which can be committed.

The example apps need these locally to get real push tokens, but never commit them. `.claude/settings.local.json` and `.claude/worktrees/` are ignored too.
