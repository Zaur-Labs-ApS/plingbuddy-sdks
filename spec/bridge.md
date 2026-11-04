# PlingBuddy bridge

The framework-neutral command API each native SDK ships as `Bridge`, so a framework SDK (Flutter today; React Native, Capacitor or Unity later) is only a translation layer. It's the same idea as Airship's `airship-mobile-framework-proxy`. The operations behind the commands are in `spec/api.md`.

## Shape

```
handle(command, argumentsJson) → result JSON | error {code, message}
setEventListener(listener?)    listener receives (name, payloadJson)
```

- Arguments, results and event payloads are **JSON text**, so every framework can pass them: Flutter channels, React Native TurboModules, Capacitor, and Unity, which only passes strings.
- `handle` answers once, on the main thread. Event listeners are called on the main thread too.
- The bridge is one process-wide instance, `Bridge.shared`. It's created on first access, which only wrappers do.
- **The bridge validates arguments and applies the defaults** below, so wrappers don't repeat the rules. Data rules (`spec/api.md`, *Data rules*) are checked by the SDK behind it and reported as `error` events, like every reported error.

## Command errors

A command that can't be run answers an error instead of a result.

| `code` | When |
|---|---|
| `not_implemented` | The command isn't known. |
| `malformed_arguments` | The arguments aren't a JSON object, a required argument is missing, an argument has the wrong JSON type, or a notification preference is neither `"all"` nor `"required"` (a wrapper maps its own enum to it, so another value is the wrapper's bug). The message names the argument. |

- An argument the command doesn't know is ignored, so a newer wrapper can talk to an older SDK.
- Everything else (invalid data, not initialized, backend failures) is reported as an `error` event, and the command answers its default result, as the operation does.

## Commands

| Command | Arguments | Result |
|---|---|---|
| `initialize` | `applicationId` (string, required); `baseUrl` (string, default `productionUrl`); `showNotificationsInForeground` (bool or null, default null); `fetchLocaleAndTimezone` (bool, default false); `hasIdentityTokenProvider` (bool, default false); `externalId` (string or null); `recipientData` (object or null, as `setRecipientData`'s arguments); `deviceProperties` (object or null) | `null` |
| `login` | `externalId` (string, required); `identityToken` (string or null) | `null` |
| `logout` | none | `null` |
| `setRecipientData` | `email`, `country`, `language`, `timezone` (each string or null; null leaves it unchanged, `""` clears it); `metadata` (object or null); `notificationPreference` (`"all"`, `"required"` or null) | `null` |
| `setNotificationPreference` | `preference` (`"all"` or `"required"`, required) | `null` |
| `setTags` | `tags` (object of string, number or bool values, required) | `null` |
| `removeTags` | `keys` (array of strings, required) | `null` |
| `setDeviceProperties` | `properties` (object, required) | `null` |
| `deleteRecipient` | none | `"deleted"`, `"pending"` or `"refused"` |
| `askForPermission` | `settingsPrompt` (object or null: `title`, `message`, `openButton`, `cancelButton`, each string or null) | bool |
| `permissionStatus` | none | `"granted"`, `"provisional"`, `"denied"` or `"notDetermined"` |
| `pushToken` | none | string or null |
| `provideIdentityToken` | `requestId` (string, required); `token` (string or null); `failed` (bool, default false; with `true`, `token` is ignored) | `null` |

- `initialize` with `hasIdentityTokenProvider: true` gives the SDK a provider that raises `identityTokenRequested` and waits for the matching `provideIdentityToken`.
- `provideIdentityToken` for an unknown or expired `requestId` is ignored and answers `null`.
- `deleteRecipient` saves the deletion before `handle` returns, so a command sent after it is held until the deletion ends; its result comes once the first attempt ended.

## Events

| Name | Payload |
|---|---|
| `error` | `{"code", "message", "field" (or null), "transient"}`, as in `spec/api.md` *Errors* |
| `identityTokenRequested` | `{"requestId", "externalId"}` |

**Identity token requests:**
- A request is answered with `provideIdentityToken` within **10 s**: `{requestId, token}` with the provider's answer, token or null, or `{requestId, failed: true}` when the app's provider threw.
- `failed: true` is a provider failure (`spec/api.md`, *Identity*): after an identity refusal, the SDK asks again later. So is no answer in time, and a request a newer one replaced. The wrapper reports the app's error itself, naming only its type; the SDK doesn't report it again.
- A `null` token is no token for this user: after an identity refusal, the sync stops until the next `login`, `logout` or `initialize`.
- There's at most one open request, because the SDK runs one write at a time.

**Buffering:**
- Events raised while no listener is attached are kept and delivered, in order, when one attaches.
- At most **50** are kept; past that, the oldest is dropped.
- The buffer exists only once the bridge has been created, so a native app that never touches the bridge keeps nothing.
- `identityTokenRequested` isn't in that buffer, so `error` events can't push it out. The open request is kept apart and delivered on attach while its 10 s run, and dropped when they're over.
- `setEventListener(null)` detaches the listener; later events are buffered again.

## Adding a framework

1. Forward the commands and events: one channel or module method for `handle`, one event stream for the listener.
2. Forward the platform hooks the framework owns (`spec/api.md`, *Platform hooks*): on iOS the app delegate's APNs callbacks, `installNotificationDelegate(leavingAlone:)` at launch, and the notification delegate if the framework claims it; on Android `PlingBuddy.handleIntent`.
3. Write the API in the framework's idiom, with the names of `spec/api.md`.
4. Test the translation with one parametrized test over the command table: each API call produces its command and arguments, and each result and event comes back as the framework's type.
5. Write a README and an example, and add CI.
