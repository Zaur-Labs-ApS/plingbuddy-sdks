# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository layout

Client SDKs for the notification backend, one directory per platform/framework. Currently only `flutter/notification_backend/` exists (a Flutter plugin with native Android and iOS code); it has its own `CLAUDE.md` with commands and architecture.

## The backend

The server these SDKs talk to lives in the sibling repo `../notification-backend`, which has its own `CLAUDE.md`. It's a Django 6 / DRF app on Python 3.14 that runs in Docker (`docker compose up`) with Postgres 18 and Redis, serving on `:8000`. Edits there are denied in `.claude/settings.local.json`, so change it from its own session. When an SDK change touches a payload or path, check the backend's `subscriptions/api/v1/sdk/` (serializers, views) and `subscriptions/models.py`. Its OpenAPI schema is served at `/sdk/v1/schema/`, with Swagger UI at `/sdk/v1/docs/`.

Data is nested as organization → application → recipient (a person) → subscription (a device). Each application has one connection per provider, `apple` (APNs) or `firebase` (FCM).

### SDK API contract

All SDK endpoints are under `/sdk/v1/subscriptions/` and take JSON:

| Endpoint | Fields | Answer |
|---|---|---|
| `POST recipients/register/` | `application_id`, `external_id`, `email`, `country` (ISO code), `language`, `timezone`, `metadata` | 201 `{"uuid"}` |
| `PUT recipients/<uuid>/update_info/` | same as register | 204, no body |
| `POST register/` | `application_id`, `recipient_id`, `provider`, `provider_token`, `provider_data`, `is_subscribed`, `app_version`, `operating_system`, `operating_system_version`, `device_properties` | 201 `{"uuid"}` new, 200 `{"uuid"}` existing |
| `PUT <uuid>/update_info/` | register fields except `recipient_id` and `provider` | 204, no body |

- There's no authentication. The `application_id` in the body plus the UUID in the path act as the credential, and every miss is answered as "not found" (404, or 400 on `recipient_id`). An SDK can't tell a wrong application id from a deleted record.
- Recipient register is idempotent only with an `external_id`: the same one returns the existing recipient. Without it, every call creates a new recipient, so SDKs must store the returned uuid and update from then on.
- Subscription register with a token already known in the application moves that subscription to the given `recipient_id`, updates it, and returns 200. That's the only way to move a device to another recipient. The update endpoint silently ignores `recipient_id` and `provider`, because DRF drops fields a serializer doesn't declare.
- On updates, `null` clears a field (JSON fields become `{}`), a dict is merged into a JSON field, and anything else replaces it. To clear `metadata` or `device_properties`, send `null`; sending a partial dict won't remove keys.
- `provider_token` may be `null`, which is what the SDKs send without permission. The backend sets `unsubscribed_at` when `is_subscribed` turns false and clears it when it turns true. Every subscription write also updates `last_seen_at`.
- A token already used by another subscription in the application is refused on update with 400 `{"provider_token": "Provider token is invalid."}`. An `external_id` already in use is refused with `error_code: "does_already_exist"`.
- `language` must be one of `en`, `da`, `sv`, `no`, `fi`, `de`, matching the SDKs' `Languages` enum.
- Nothing on the backend sends notifications yet. The APNs and FCM provider classes exist, but they're only used to test a connection from the dashboard.

## CI

`.github/workflows/unittests.yml` runs on PRs to `main` with three jobs: Flutter (analyze + Dart tests for the plugin and the example app), Android (Robolectric unit tests via Gradle) and iOS (XCTest on a simulator). Flutter is pinned via `FLUTTER_VERSION` in the workflow, and all paths are relative to `flutter/notification_backend`. Actions are pinned by commit SHA with the version in a trailing comment; keep that style when bumping.

The workflow can be run locally with [act](https://github.com/nektos/act); `.actrc` (gitignored) sets the amd64 container architecture and a pinned `catthehacker/ubuntu` image. The iOS job can't run under act.

## Claude Code hooks

`.claude/hooks/guard-git-push.sh` blocks `git push` everywhere except cloud sessions on a non-main branch without force. It matches any Bash command whose text contains `git` followed later by `push` as words, so even reading the hook by filename with `cat` (`guard-git-push.sh`) gets blocked; use the Read tool for it. The same goes for a commit message containing "push": write the message to a file and use `git commit -F <file>`.

## Secrets kept out of git

`.gitignore` excludes APNs keys/certificates (`*.p8`, `*.p12`, `*.cer`, `*.mobileprovision`), Firebase config (`google-services.json`, `GoogleService-Info.plist`), Android signing files and `.env*`. The example apps need these locally to get real push tokens, but never commit them.
