# Event queue

The on-device queue of notification and device events waiting to be sent to `POST sdk/v1/events/notifications/` and `POST sdk/v1/events/devices/`. Both native SDKs keep it in the same format, and on iOS the app and its Notification Service Extension share it. This file is the only description of the format; the SDKs' rules in `.claude/rules/` point here.

## Where it lives

- **Android**: `noBackupFilesDir/plingbuddy_events/`, which Auto Backup and device transfer leave out.
- **iOS**: `plingbuddy_events/<host app bundle id>/` in the App Group container when the app has one, so the app and its extension share it, otherwise `plingbuddy_events/` in the app's Application Support directory. When an App Group is added, the events waiting in Application Support move into the group's queue with the state file, keeping their names.
  - The extension reads the host's bundle id from its containing app's bundle, as the state store does (`docs/internal/design/native-brain.md` 4.1).
  - `isExcludedFromBackup` is set on the directory.
  - Files are written with `.completeUntilFirstUserAuthentication`, so the extension can write while the phone is locked after its first unlock.

A device-to-device transfer can still copy the directory. The state store empties the queue when it finds another device's anchor or a corrupt state file, and senders remove events stamped with another installation (below).

## Files

- One JSON file per event, named `<creation time in ms since the epoch, 13 digits, zero-padded>-<lowercase random UUID>.json`, so sorting the names sorts the events oldest first.
- Content:

  ```json
  {"endpoint": "notifications", "installation_id": "…", "event": {"notification_id": "…", "event_type": "received", "occurred_at": "2026-10-07T11:30:00.123+02:00"}}
  ```

  - `endpoint`: `notifications` or `devices`, the last part of the endpoint's path.
  - `installation_id`: the installation the event happened under, or `null` when the device had no accepted installation yet. Only an installation the backend has accepted at least once is ever stamped.
  - `event`: the event as the backend takes it.
- `occurred_at` is ISO 8601 with milliseconds and the device's offset (`2026-10-07T11:30:00.123+02:00`), or `Z` at UTC.
- A notification event is only built when `notification_id` is a canonical UUID (8-4-4-4-12 hex digits, any case), and `reason` only takes the backend's suppression reasons. The backend refuses a whole batch for one malformed event, so a malformed event is never queued.

## Writing

- `add` writes `<name>.tmp`, syncs it to disk and renames it to `<name>`. The rename is atomic, so a reader sees a whole event or none.
- After adding, the oldest events past **1000** are deleted.
- An event that can't be encoded as JSON (for example a `NaN`) isn't queued.

## Reading

`pending()` returns the events oldest first and, while it reads, deletes:
- events older than **30 days**;
- files that can't be read or decoded;
- `.tmp` files older than **1 minute** (a younger one may still be being written).

Ages always come from the timestamp in the file name, never from file dates. Reading file dates is an Apple required-reason API, and the name is enough.

`remove(names)` deletes the named events and accepts only plain event names (no paths). Removing a file that's already gone is a no-op.

## No lock

The queue has no lock. Adding never rewrites a shared file, so threads, processes, and the iOS app and extension can add and remove at the same time without losing events. On iOS, no file lock is held in the App Group while the system suspends the app, which it would answer by ending it with `0xdead10cc`.

The cost is accepted:
- Two senders can send the same event. The backend counts notifications, not events, so a duplicate is harmless.
- Two adds at the cap can each drop an old event.

## Sending

Two senders read the queue.

**The one-shot reporter** (Android messaging service, dismiss receiver and tap handling; the iOS extension and notification delegate):
- It reads the state file. With an accepted installation it stamps the event with it; without one it stamps `null`. While a deletion of the recipient is pending (`spec/api.md`, *Deleting the recipient*), it stamps the event with the installation but doesn't send it, so nothing goes out under an installation that's about to be deleted. Once it's deleted, the stamp names another installation, so an event queued just as the queue was emptied is removed unsent too; after a refusal it's sent as usual. A report that read the state just before the deletion was saved may still send; `spec/api.md` (*Deleting the recipient*) says why that's harmless.
- It queues the event (or a notification's events together), then sends them once, without retrying, with 10 s timeouts.
- A 2xx removes them, and so does a 400, which the backend answers for a batch it will never take. Anything else (network error, 5xx, 429) keeps them for the retrying sender.
- It sends even if queuing failed.
- It sends only with an accepted installation; otherwise it only queues.
- It ignores `Retry-After`: each push sends at most once, well inside the per-installation limit.

**The retrying sender** (the brain's `QueuedEventSender`) sends everything else. Rounds, batches and retries are described in `spec/api.md` (*Event sending*) and tested by the conformance scenarios.

**Stamps when sending:**
- An event stamped with the current installation is sent under it.
- An unstamped event is sent under the current installation once that installation has been accepted. Until then it waits.
- An event stamped with any other installation is removed unsent. The installation it happened under was replaced, either after a `404` or by another device's state that a transfer copied.

**The queue is emptied, stamped and unstamped alike,** when:
- the backend deleted the recipient (`deleteRecipient`): the events are about the user it erased;
- the scope changes (another application id or base URL);
- the state file is corrupt and set aside;
- the state file carries another device's anchor.

In the last two cases the device can't tell whether its unstamped events are its own.

## Request body

```json
{
  "application_id": "…",
  "installation_id": "…",
  "installation_secret": "…",
  "events": [ … at most 100 events … ]
}
```

The backend answers `204` when it stored the batch, `400 {"installation_id": ["Installation not found."]}` for an unknown installation or a wrong secret, and `400 {"events": [...]}` for a malformed batch. Either 400 drops the batch.
