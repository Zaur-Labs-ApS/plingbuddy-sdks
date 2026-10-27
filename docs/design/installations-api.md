# Installations API (hand-off for the backend session)

Status: **decided (2026-10-27), not implemented.** This file is self-contained. The backend session implements it in the backend repo and:
- writes the matching `SDK_CHANGELOG.md` entry, as for every SDK API change;
- updates the backend's `CLAUDE.md` and `.claude/rules/src/subscriptions/CLAUDE.md`: the endpoints, the throttle keys, and the "SDK API never says what exists" invariant with the exception in section 2;
- copies section 8 into the backend `CLAUDE.md`'s accepted trade-offs.

Once it's implemented, this status line says so, with the date. From then on the backend's `SDK_CHANGELOG.md` and schema win over this file. The SDK side is in `native-brain.md` next to this file. The backend repo keeps a copy at `docs/design/installations-api.md`; change both together.

It replaces the four recipient and subscription endpoints of `/sdk/v1/` with one endpoint. It's a breaking change inside v1, decided because nothing is live yet. **Existing data is cleared:** the migration deletes every recipient and subscription (and with them their notifications and events), and there's no migration of old registrations.

## 1. Why

Today the backend hands out the ids, and the SDK juggles them: a register whose answer is lost leaves an orphan, stored ids go stale (404s, 400 keyed `recipient_id` or `provider_token`), and signing in and out is a multi-step claim-or-move protocol with a pending-logout marker.

Now the device makes its own id and sends its whole desired state in one idempotent call. In Django terms the endpoint is an `update_or_create` keyed on the device's id, and user switching happens inside its transaction.

## 2. Credentials

- **Installation id**: a random UUID version 4 the device generates once per install (and per application and backend). It's in the URL.
- **Installation secret**: 32 bytes the device generates with it, sent in the body as unpadded base64url, exactly 43 characters of `[A-Za-z0-9_-]`.
- Both come from the device's **cryptographic** random source (Kotlin `SecureRandom` and `UUID.randomUUID()`, Swift `SecRandomCopyBytes` and `UUID()`), never a general-purpose random generator, which could be predicted.
- The backend stores the SHA-256 of the decoded secret bytes and compares in constant time. A fast hash is enough because the secret has 256 random bits: there's nothing to guess, unlike a password.
- **Why both**: the API has no user authentication, and the id ends up in proxy and server access logs because it's in the URL. The secret travels only in bodies, which aren't logged, and only its hash is stored, like a Django password hash. Only the device that made the installation can write to it.
- A leaked id alone can't read or change anything. It can confirm that the installation exists (an existing id with a wrong secret is a 404, while an unknown id would be created). That's accepted.
- The backend refuses ids that aren't version 4 (404). That only catches an SDK that builds ids the wrong way; it can't tell a derived id from a random one.

## 3. `PUT /sdk/v1/installations/{installation_id}/`

Header: optional `Authorization: Bearer <identity token>`, as today.

```json
{
  "application_id": "…",
  "installation_secret": "…",
  "revision": 17,
  "external_id": "user-42",
  "recipient": {
    "email": "a@example.com",
    "country": "DK",
    "language": "da",
    "timezone": "Europe/Copenhagen",
    "metadata": {"plan_started": "2026-10-01"},
    "tags": {"plan": "pro", "beta": null}
  },
  "provider": "apple",
  "provider_token": "…",
  "environment": "production",
  "is_subscribed": true,
  "app_version": "1.4.0",
  "operating_system": "ios",
  "operating_system_version": "26.1",
  "device_properties": {"model": "iPhone17,1"}
}
```

### Fields

- `installation_secret`: required, as in section 2 (400 keyed `installation_secret` if it isn't 43 base64url characters decoding to 32 bytes).
- `revision`: an integer from 1 to 2^53 − 1. The device increases it for every new snapshot of its state, and a retry of the same snapshot sends the same number. It stops an older attempt from overwriting a newer one (step 4).
- `external_id`: who the user is, as the app sees it. A string is that user, and `null` means anonymous. **The app is the authority**: every call sends the user the app has now. **Required**: declared as `CharField(required=True, allow_null=True, allow_blank=True, max_length=255)`. `null` or `""` means anonymous. A body without the key is a 400 keyed `external_id`, so an SDK bug that leaves it out can't log a user out. DRF trims whitespace.
- `recipient`: optional. Today's recipient `update_info` semantics, applied to the recipient step 2 resolves:
  - JSON fields are merged into what's stored;
  - `null` for a tag removes it;
  - `country`, `language` and `timezone` drop a value they don't know (`SkipField`).
  - The device only sends the fields that changed.
- Device fields: today's subscription register semantics.
  - `provider` is required, and an existing installation's `provider` can't change (400 keyed `provider`).
  - `environment` is required for `apple` and refused for `firebase`.
  - `provider_token` may be `null` (no permission).
- No NUL character anywhere in `metadata`, `device_properties` or `tags`, at any depth: a 400 keyed by that field. Postgres `jsonb` refuses `\u0000` with a `DataError`, which would otherwise surface as a 500 that the device retries forever.

### Imported devices and claims

- An **imported** subscription (from a CSV or OneSignal import) has a push token but no installation id and no secret hash. Until a device claims it, it's **unclaimed**, and `installation_secret_hash IS NULL` is the flag; no separate field is needed. A `claimed_at` timestamp for the dashboard is optional.
- **Imports store Apple tokens lowercased.** The SDKs send APNs tokens as lowercase hex (as today's SDK does, which APNs accepts), and a claim compares tokens exactly. Without lowercasing, a CSV with upper-case hex would never be claimed, and the phone would get a second row and every campaign twice.
- **Claim**: a brand-new installation's first call whose `provider` and `provider_token` match an unclaimed import takes that row over. It gets this installation id and the secret's hash (step 6) and keeps its history and notifications. That works like a one-time code: once the secret hash is filled, the push token can never claim the row again.
- A claim gives the device back its **device row**, never a **user**. The import's recipient only becomes the "current recipient" in step 2's table. Where the installation ends up is decided like any other call: the app's `external_id` keeps it there, moves it or logs it out, and with identity verification on, staying on an imported user needs that user's token (step 3).
- Only an installation's first call can claim. If that call had no token (permission not granted yet), the import isn't claimed. When a later call sends its token, the import just loses the token (step 6), and its history stays on the import row.
- An unclaimed import stays claimable forever.
- A token held by a row that's already claimed (any installation) is handled the normal way: a new installation sending it is created as usual and takes the token (step 6), but not the history.

### Order of checks

Each check only uses what the earlier ones let through, so no answer tells a caller more than it may know:
1. The identity token's signature and expiry, as today's `SDKViewSet.verify_identity` does it: it reads only `application_id` from the body and ignores the header when that application doesn't verify identities.
2. Stateless validation of the body: formats, required fields, `environment` against `provider`, NUL.
3. The secret: the installation's `installation_secret_hash` is read **without a lock** and compared. A mismatch is a 404 before any lock is taken, so a caller with a wrong secret can't hold the real device's row lock. This is safe because a filled hash never changes: there's no rotation, and a claim only fills an empty one.
4. Everything that depends on stored state.

### Semantics, in one transaction

Steps 1 to 4 read, lock and check; nothing is written until they have passed.

1. **Lock the devices.** In one `select_for_update()` ordered by `pk`, lock the installation (by `application` and `installation_id`) and every subscription of the application holding the sent `provider_token` for the same `provider`. (An existing installation's secret was already compared, check 3.) If it doesn't exist and the token's holder is an **unclaimed import**, this call claims it (the subsection above), and the import is the installation from here on.
2. **Resolve the recipient. Lock first, then decide.** Lock the current recipient (the installation's, or the claimed import's) and the application's recipient with the requested `external_id`, if any, in one `select_for_update(no_key=True)` ordered by `pk`. Then apply the table to the values the locked rows hold. Deciding before locking would let an import that gives the current recipient an external id in between turn an identify into a rename. `no_key` is what `check_recipient_identity` uses today: a plain `FOR UPDATE` would block concurrent subscription inserts under that recipient, which take `FOR KEY SHARE` for their foreign key.

   | Current recipient | Requested `external_id` | Result |
   |---|---|---|
   | none (new installation) | `null` | Create an anonymous recipient. |
   | none (new installation) | `X` | Use the recipient with `X`, creating it if there's none. |
   | anonymous | `null` | Keep it. |
   | anonymous | `X`, and a recipient with `X` exists | Move the installation to it. |
   | anonymous | `X`, and none exists | **Identify**: give the anonymous recipient `X`. It keeps its tags and history. |
   | has `X` | `X` | Keep it. |
   | has `Y` | `X` | Move to the recipient with `X`, creating it if there's none. `Y`'s recipient is never renamed. |
   | has `Y` | `null` | **Logout**: create a new anonymous recipient and move the installation to it. |

   For a claimed import, the "current recipient" is the import's, so the table decides as for any installation. For example, an import of user `Y` claimed by a call with `external_id` `Y` stays on `Y` (with `Y`'s token when verification is on), and the same claim with `null` is a logout.
3. **Identity verification**, only when the application has it on: if the resolved recipient has an external id, the call needs a token for it. That covers every check-in of a signed-in device, a move and an identify. An anonymous recipient needs none. Leaving a user (a logout or a switch) needs nothing more, because the secret already proves the device. The answers are today's: `401 identity_token_required`, `_expired`, `_invalid`, and `403 identity_mismatch`.
4. **Revision.** If the stored `revision` is higher than the one sent, the call is a stale attempt: answer `409 {"revision": <stored>}` and change nothing. The device then resends its current state with the stored revision + 1. No cap on jumps is needed, because only the device can write.
5. **Write the recipient**: create, identify or move as resolved, then apply `recipient` to it. The 100-tag limit is checked after merging (400 nested under `recipient`, as below).
6. **Write the device.**
   - **First**, every other subscription of the application holding the same `provider` and token loses it: `provider_token` becomes `null`, `is_subscribed` false, and `unsubscribed_at` is stamped as `stamp_unsubscribed_at` does. The token names the physical device. This has to come first: `uniq_application_provider_token` isn't deferrable, so writing the token while another row still holds it fails every time, rerun or not.
   - **Then** insert the installation (with the secret's hash and `created_revision`), claim the import (set its installation id, secret hash and `created_revision`, which closes it to further claims), or update it, with the device fields.
7. **Check in**: store `revision`, set the installation's `last_seen_at`, and call `Recipient.mark_seen`, on every call that gets this far, also when nothing else changed. The device sends an unconditional check-in once per app process, at its first foreground, never on a background start such as a push waking the app.

### Answers

| Status | When | Stored |
|---|---|---|
| `201` | The call inserted the installation or claimed an import, or the row was created by a call with this same `revision` (stored as `created_revision`), so a retry of the creating call after a timeout gets 201 again. A 201 for an installation the device used before tells it the backend recreated it (after a delete on the dashboard or the platform API), so the device sends its data again. | yes |
| `204` | Otherwise. No body. | yes |
| `400` | Keyed by field: `application_id` (configuration error), `installation_secret`, `revision`, `provider`, `environment`, `external_id`, a device field, or a recipient field nested under `recipient`, for example `{"recipient": {"tags": [...]}}`. | nothing |
| `401`/`403` | Identity, as above. | nothing, including rows the call would have created |
| `404` | A malformed or non-v4 id in the path, or a wrong secret. A deleted installation isn't a 404: the next call recreates it (201). | nothing |
| `409` | Stale revision, body `{"revision": <stored>}`. | nothing |
| `429` | Rate limited, with `Retry-After`, as today. | nothing |

**Idempotent**: the same body twice leaves the same state, so the device retries any transient failure (network error, timeout, 5xx, 429 after its wait). **Ordered**: `revision` refuses an older snapshot, for example a timed-out attempt still running on the server while the device had already sent a logout.

## 4. Concurrency

The races the transaction must survive, with the mechanism that prevents each one. The exact code is the backend session's choice.

- **Lock order**: devices first, then recipients, each group in `pk` order (steps 1 and 2). Two devices swapping tokens, or switching between the same two users in opposite directions, always take the locks in the same order and can't deadlock with each other. It also keeps the backend's invariant of locking a device before its recipient.
- **Two calls for the same installation**: the row lock (`select_for_update`) makes the second wait for the first to commit and then read its result, so a stale read-modify-save can't write an older token or recipient back.
- **An import batch at the same moment** (rare): an import inserts devices and then locks recipients, while a `PUT` locks recipients and then writes its device, so the two can deadlock and Postgres aborts one. The device retries its `PUT` (a 5xx), and the import reruns its batch, treating a deadlock like its constraint races.
- **Two new installations claiming the same import at once**: both lock the import's row in step 1, so the second waits until the first commits. It then sees the secret hash filled, so the import is no longer unclaimed, and the call goes the normal way: a new installation that takes the token, but not the history.
- **A stale attempt after a newer one**: the lock orders calls by when they reach the database, not by when the device made them. The `revision` check under the lock is a conditional write that refuses the older one.
- **Constraint races**: steps 1 to 7 run in one `transaction.atomic()`. When an insert or save raises `IntegrityError` from one of the constraints below, the whole transaction is rolled back and run again from step 1 in a fresh transaction, at most 3 times, then a 5xx. The rollback also discards any recipient it created and releases every lock it held. Postgres raises the error only once the other transaction has committed, so the rerun sees its row. Rerunning the whole transaction rather than a savepoint keeps the lock order. The constraints:
  - (`application`, `installation_id`), unique: two first calls for a new installation (a retry overlapping a slow first attempt);
  - `uniq_application_provider_token`: two calls setting a token no row holds yet;
  - `uniq_application_external_id`: two installations identifying with the same new external id.

## 5. Events

`POST /sdk/v1/events/notifications/` and `POST /sdk/v1/events/devices/` take `installation_id` and `installation_secret` in the body instead of `subscription_id`. An unknown installation, another application's, or a wrong secret is `400 {"installation_id": ["Installation not found."]}`, and the device drops the batch, as today.

## 6. Throttling

`SDKDeviceThrottle` (`common/throttles.py`) today keys on the path's `pk` or the body's `subscription_id`, and doesn't limit a call it can't key. It must key on the installation id **and** a hash of the sent secret: the path's id plus the body's secret on the `PUT`, and the body's `installation_id` plus secret on both events endpoints. A call with a wrong secret then counts in a bucket of its own, so a leaked id can't use up the real device's `sdk_update` and `sdk_events` budgets. Refused secrets are also counted per id alone, in a scope of their own at the `sdk_update` rate, so a leaked id can't be used to hammer the installation either. The per-IP limit still applies. Tests: the 61st events call in a minute from one installation gets a 429, and calls with a wrong secret don't count against it.

## 7. Removed, and the model

The removed endpoints are `POST subscriptions/recipients/register/`, `PUT subscriptions/recipients/{id}/update_info/`, `POST subscriptions/register/` and `PUT subscriptions/{id}/update_info/`.

The dashboard, platform API and imports keep working on recipients and subscriptions. How the installation maps onto `Subscription` is the backend's choice; for example, nullable `installation_id` (unique per application), `installation_secret_hash`, `revision` and `created_revision` fields. The migration that adds them also deletes every existing recipient and subscription. Imported rows leave the new fields empty, and an empty `installation_secret_hash` is what marks an import as unclaimed (section 3).

## 8. Accepted trade-offs

- A leaked installation id can confirm that the installation exists.
- The app is the authority on who the user is. An import that gives an SDK device's recipient an external id lasts until that device's next call, unless the app has called `login` for that user.
- A push token is enough to claim an unclaimed import: first come, first served. It brings the device row and its history, never control of the imported user, which follows the app's `external_id` and identity verification.
- An import is only claimed by an installation's first call. If that call had no token, the import keeps its history and loses the token later.
- A migrated app that doesn't pass its user to `initialize` (or call `login` in the same turn) moves its claimed device through a new anonymous recipient on the first call, and back on `login`. That anonymous recipient is left behind.
