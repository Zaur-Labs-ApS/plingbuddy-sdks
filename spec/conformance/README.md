# Conformance scenarios

The shared behaviour tests of the two native brains. Each SDK's test target runs every scenario in this directory's `*.json` files against its real brain, with fakes for the backend, the clock and the platform, and both run the same files.

- A scenario that passes on one platform and fails on the other is a bug in that SDK, never a reason to fork the scenario.
- **The JSON is generated.** `generate_scenarios.py` is the source: add or change a scenario there, run `python3 spec/conformance/generate_scenarios.py`, and commit the script and the JSON together. The Android CI job runs it with `--check`, which fails when a JSON file differs from what the script writes, so a hand edit fails the build.
- A scenario that turns out wrong is fixed here, in its own commit. When the fix changes behaviour that `docs/internal/design/native-brain.md` or `spec/api.md` describes, those change first.
- The runners fail when they find no scenario files, or a file without scenarios.
  - Android passes the directory as a Gradle `systemProperty`, declared with `inputs.dir` so a changed scenario reruns.
  - iOS finds it from `#filePath`.

Each scenario states one business rule. The format below is what the runners implement, so keep the two in step.

## Files

Every `*.json` file in this directory is a JSON object with one key, `scenarios`, holding an array of scenarios. Files group scenarios by topic. Scenario names are unique across all files.

```json
{
  "name": "login-from-anonymous-resends-the-record",
  "rule": "Signing in from anonymous sends the whole record again, because the device may move to a recipient that lacks it.",
  "platforms": ["android", "ios"],
  "given": { … },
  "when": [ … ],
  "then": { … }
}
```

- `name`: kebab case, unique.
- `rule`: the requirement in one sentence.
- `platforms`: optional, default both. Only for rules that really differ by platform, such as the APNs environment.

## Placeholders

Credentials are random, so scenarios name them with placeholders:
- `<installation N>`: an installation id.
- `<secret N>`: an installation secret.

N is a number. In `given`, a placeholder stands for a fixed value the runner substitutes:
- `<installation N>` is `00000000-0000-4000-8000-` followed by N as 12 zero-padded digits;
- `<secret N>` is 40 `S` characters followed by N as 3 zero-padded digits.

A placeholder may also stand inside a longer string, as in a `url` or in `errorTextExcludes`; it's replaced by its value there.

In `when` and `then`:
- A placeholder that `given` didn't use is **bound** to the first value it's compared with. `then` is checked in a fixed order (below), so `puts` binds before the keys that only read values. A placeholder that's still unbound where only its value is needed fails the scenario. That value must be a version 4 UUID (`<installation N>`) or match `^[A-Za-z0-9_-]{43}$` (`<secret N>`).
- After that, every comparison must see the same value, and two different placeholders must have different values.
- `<any>` matches any value that is present.

## The clock

The fake clock starts at `2026-10-01T10:00:00.000Z`, and the device's time zone is UTC, so `occurred_at` reads like `2026-10-01T10:00:00.000Z`.

Only `advance` moves the clock, and a timer fires when the clock reaches its deadline exactly. A rate-limit pause is over at its deadline. Every wait runs on the clock:
- in-call retry delays;
- the 20 s request timeout;
- the 15 s token timeout;
- catch-up;
- rate-limit pauses;
- the event retry.

## `given`

All keys are optional.

### `given.state`: the stored state, as logical fields

| Field | Meaning | Default |
|---|---|---|
| `applicationId`, `baseUrl` | The stored scope. | none |
| `installationId`, `installationSecret` | The installation. | none |
| `revision` | The last revision used. | 0 |
| `accepted` | Whether the installation was ever accepted. | false |
| `externalId` | The stored user, or null. | null |
| `recipient` | The record: `email`, `country`, `language`, `timezone`, `notification_preference`, `metadata`, `tags`. | `{}` |
| `dirty` | Keys of the record marked dirty: `email`, `metadata.<key>`, `tags.<key>`, and so on. | none |
| `lastAcceptedToken` | The push token of the last accepted `PUT`. | null |
| `lastPermission` | The last permission status stored. | none |
| `deviceProperties` | The device properties the app set. | `{}` |
| `anchor` | The device anchor the state was made on. | the platform's `anchor` |

Without `given.state`, the device has no state file.

When `accepted` is true, the **last accepted values** are what the state says plus the device as `given.platform` describes it: the stored `externalId`, the record without its dirty keys, `lastAcceptedToken`, `deviceProperties`, and the platform's app and OS versions and APNs environment. So a seeded installation differs from what was accepted only where a scenario makes it differ.

When `given.state` names an accepted installation and `given.backend.installations` doesn't name it, the fake backend is seeded with it: the same secret, its `revision`, and `createdRevision` 1.

### `given.queue`: queued events

A list of `{"endpoint", "installation", "event", "repeat"}`:
- `installation`: the stamp, a placeholder or null.
- `repeat`: optional, how many copies to queue. The copies' `occurred_at` stays the same, and their file names follow the clock.

### `given.platform`: device facts

| Field | Meaning | Default |
|---|---|---|
| `inForeground` | Whether the process starts in the foreground. | true |
| `permission` | `granted`, `provisional`, `denied` or `notDetermined`. | `notDetermined` |
| `promptAnswer` | What the system prompt answers: `granted`, `provisional` or `denied`. | `granted` |
| `token` | The push token the token source answers while notifications are allowed. | `"push-token-1"` |
| `tokenDelay` | Milliseconds before the token source answers; `"never"` for never. | 0 |
| `appVersion` | | `"1.2.3"` |
| `osVersion` | | `"15"` |
| `apnsEnvironment` | iOS: the `aps-environment` entitlement, or null. | `"production"` |
| `locale` | `{"language", "region", "timezone"}`; a missing key can't be detected. | `{}` |
| `anchor` | The device anchor. | `"device-a"` |

### `given.backend`: the fake backend

The fake answers like the backend's installations API:
- **`PUT sdk/v1/installations/<id>/`:**
  - An id that isn't a version 4 UUID: `404`.
  - An unknown id: created with the sent secret, `revision` and `createdRevision`, answered `201`.
  - A wrong secret: `404`.
  - A sent `revision` below the stored one: `409 {"revision": <stored>}`.
  - A sent `revision` equal to both the stored one and `createdRevision`: `201`.
  - Otherwise the revision is stored and the answer is `204`.
- **`POST sdk/v1/installations/<id>/delete-recipient/`:**
  - An id that isn't a version 4 UUID, an unknown id or a wrong secret: `404`.
  - Otherwise the installation is removed and the answer is `204`.
- **`POST sdk/v1/events/<endpoint>/`:**
  - An unknown installation or a wrong secret: `400 {"installation_id": ["Installation not found."]}`.
  - No events, or more than 100: `400 {"events": ["…"]}`.
  - Otherwise `204`.

Fields:
- `installations`: seeds, `{"id", "secret", "revision", "createdRevision"}`.
- `answers`: scripted answers, used before the model in order, each for the next `times` matching requests (default 1):

  ```json
  {"request": "put", "status": 400, "body": {"recipient": {"email": ["Enter a valid email address."]}}, "headers": {"Retry-After": "30"}, "times": 1}
  ```

  - `request`: `put`, `delete`, `events` (either events endpoint), `notifications` or `devices`.
  - `error`: instead of `status`, `"network"` for a network error, `"timeout"` for a request that never answers (the 20 s timeout ends it), or `"committed_then_network"` for a request the model answers and stores, followed by a network error instead of its answer (a `PUT` the backend committed whose answer was lost).
  - `hold: true`: the request waits unanswered until a `release` step, then gets the answer. Without `status` or `error`, the model answers it on release.
  - A scripted answer with a `status` or `error` bypasses the model, so nothing is stored, except `committed_then_network`.

## `when`: steps

The steps run in order. After each one, the runner **settles**: it runs posted main-thread work and background work until nothing is runnable, without moving the clock. Requests are answered while settling, except held ones.

| Step | Meaning |
|---|---|
| `{"call": "<operation>", "arguments": {…}}` | Calls the public API. The arguments are those of `spec/bridge.md`. For `initialize`, `"identityTokenProvider": ["token-a", null]` gives a provider that answers those values in order, then null; an answer of `{"fails": "<message>"}` makes it throw an error with that message instead. |
| `{"together": [steps]}` | Runs the `call` steps in one turn of the main thread, then settles once. |
| `{"lifecycle": "foreground"}`, `{"lifecycle": "background"}` | The app comes to the foreground (Android `ProcessLifecycleOwner` `ON_START`, iOS `willEnterForegroundNotification`) or goes to the background. |
| `{"lifecycle": "relaunch", "inForeground": true}` | The process ends and a new one starts. Memory, timers and held requests are gone; the stored state, the queue and the backend stay. The new process starts in the foreground unless `inForeground` is false. The scenario calls `initialize` again itself. |
| `{"advance": 30000}` | Moves the clock by that many milliseconds, firing due timers in order and settling after each. |
| `{"platform": {…}}` | Changes device facts, with the fields of `given.platform`. |
| `{"release": true}` | Answers the oldest held request. |
| `{"queue": {"endpoint", "event"}}` | A native one-shot reporter queues the event, stamped as `spec/event-queue.md` says. It doesn't send it. |
| `{"backend": {"answers": [...]}}` | Adds scripted answers, after any left from `given`. |
| `{"expect": {…}}` | Checks, mid-scenario, everything a `then` can check, counted from the scenario's start. |

## `then`

Every key is optional, and a missing key isn't checked. The keys are checked in the order of this table.

| Key | Checks |
|---|---|
| `puts` | **Every** `PUT` sent, in order, retries included. Each entry is `{"installation", "revision", "body", "absent", "authorization", "url"}`, all optional. `body` is compared key by key at the top level: each key given must be present and equal, and nested objects (`recipient`, `device_properties`) must be equal as a whole. `absent` lists top-level keys that must be missing. `authorization` is the bearer token, or null for no header. `url` is the full URL. |
| `putCount` | How many `PUT`s were sent, retries included. |
| `deletes` | **Every** `delete-recipient` request sent, in order, retries included. Each entry is `{"installation", "body", "authorization"}`, all optional; `body` must equal the request's body as a whole, and `authorization` is as for `puts`. |
| `deleteCount` | How many `delete-recipient` requests were sent, retries included. |
| `events` | **Every** event request, in order. Each is `{"endpoint", "installation", "types"}`: `types` lists the batch's `event_type`s, compared as a multiset, because events queued in the same millisecond have no order. Or `"count"` instead of `types` for big batches. |
| `state` | Some logical fields of `given.state`: `applicationId`, `baseUrl`, `installationId`, `revision`, `accepted`, `externalId`, `lastPermission` and `lastAcceptedToken`. Both runners fail on any other, so add a field to both before a scenario uses it. |
| `queue` | The events left in the queue, as `{"endpoint", "installation", "type"}`, compared as a multiset. `[]` means empty. |
| `errors` | **Every** reported error, in order, as `{"code", "field", "transient"}`. `field` and `transient` are checked only when given. |
| `errorTextExcludes` | Strings that no reported error's code, message or field may contain. |
| `results` | The answers of operations, keyed by the 0-based index of their step in `when` (`"3"`), or for a call inside `together` by both indexes (`"3.1"`). |
| `identityTokenRequests` | The external ids the identity token provider was asked for, in order. |
