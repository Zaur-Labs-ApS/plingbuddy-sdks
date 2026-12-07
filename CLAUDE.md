# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository layout

Client SDKs for PlingBuddy, the notification service hosted by Zaur Labs, one directory per platform or framework. `README.md` is the overview and `LICENSE` is MIT (Zaur Labs ApS).

The brain lives in the native SDKs (`docs/internal/design/native-brain.md`): `spec/` holds the shared API, bridge and event queue specs and the conformance scenarios, `android/` the Android SDK, and `ios/` the iOS SDK, whose Swift package manifest is the root `Package.swift` and whose podspecs (`PlingBuddySDK.podspec`, `PlingBuddyExtension.podspec`) are at the root too, because CocoaPods' `:git` finds podspecs only there (each with a short `README.md` pointing to the docs site, and its Claude Code guidance in `.claude/rules/android.md` and `.claude/rules/ios.md`). `flutter/` is the PlingBuddy Flutter SDK, the Flutter plugin `plingbuddy`, a translation layer over them:
- Dart in `lib/` (public API in `plingbuddy.dart`, types in `lib/src/`), forwarding each call to the native `Bridge`.
- The channel to the Android SDK in `android/`, and to the iOS SDK in `ios/`, built with CocoaPods (`ios/plingbuddy.podspec`) or Swift Package Manager (`ios/plingbuddy/Package.swift`, the SDK by URL).
- The example app in `example/`, which wires the SDKs in from this repository.

The plugin's commands and architecture are in `.claude/rules/flutter.md`.

## Developer docs

The user-facing docs for app developers are a static site, docs.plingbuddy.com, built with [Zensical](https://zensical.org/) (the successor of Material for MkDocs, which reached end of life in November 2026) from the root `mkdocs.yml` and `docs/`. They're the only copy: the SDK READMEs only point to them.
- `docs/index.md`, `docs/getting-started.md` (the dashboard setup: account, application, connections, application id, staging, linked from every SDK's index), `docs/migrating.md` (importing recipients and devices from a CSV file or OneSignal, and how the SDK takes them over) and `docs/concepts.md` are shared; `docs/ios/`, `docs/android/` and `docs/flutter/` are one section per SDK, each self-contained, with the Flutter section covering both platforms' setup. Each SDK's rule in `.claude/rules/` loads for its section.
- `docs/<platform>/changelog.md` includes the SDK's `CHANGELOG.md`, and every Errors page the shared `docs/snippets/error-codes.md` (from `spec/api.md`'s error table), with `pymdownx.snippets`, whose paths are relative to the repo root.
- The look is the dashboard's design system, copied from the backend: `docs/assets/stylesheets/plingbuddy.css` maps its tokens (`src/static/css/tokens.css`) onto the theme's variables for light and dark, and serves its fonts (Geologica for headings, Golos Text for text, Latin subsets with their OFL licences) from `docs/assets/fonts/`. `theme.font: false` keeps Google Fonts out, so readers' browsers contact no third party. The header's symbol is inline in `docs/overrides/partials/logo.html`, so it follows the mode, and the favicon is the dashboard's. Update both copies, and the colours of the standalone `pages-root/404.html`, when the brand changes. `extra.generator: false` drops the "Made with Zensical" footer.
- `exclude_docs` keeps `docs/internal/` (the design doc and the real-push checklist), `docs/snippets/`, `docs/overrides/` (the theme overrides: page titles, link previews, the banner on versions other than the latest, and the logo) and the `docs/requirements*` files out of the site; both workflow jobs fail if any of them shows up in the build.
- A change that alters what an app developer does or sees (API, setup, behaviour, collected data) updates the affected platform pages in the same pull request, all three when the brain changes. Privacy pages are what apps' store disclosures are built from: a newly collected field goes on the native SDK's page and Flutter's. Their retention numbers, and Migrating's import rules, come from the backend; check them there when it changes.
- Pages are rendered by Python-Markdown, not GitHub's renderer: content nested in a list item (sub-bullets, code fences, paragraphs) is indented 4 spaces, and a list needs a blank line before it. GitHub-style 2- or 3-space nesting renders sub-bullets as extra numbered steps and ends the list early, without a build warning. The SDK changelogs, which the site includes, follow the same rule.
- Search engines: every page starts with YAML front matter holding a quoted `description` (at most 160 characters), its search snippet and link preview. `docs/overrides/main.html` puts the SDK section in each title (`Setup - iOS - PlingBuddy SDK docs`), since the platforms' pages share names, and adds Open Graph tags with `docs/assets/images/social.png` (1200×630).
- Every code block names its language in a `title` (```` ```swift title="Swift" ````), shown above the block, since the theme shows no language by itself; a block that's one file can name it too (`Ruby (Podfile)`). Code in several languages goes in tabs (`=== "Python"`, `pymdownx.tabbed`), as Concepts' identity token examples do; check new examples against what the backend verifies.
- User-facing wording follows *The backend* above: a service hosted for the app owner, without naming the company that hosts it (`getting-started.md` says once that it can't be self-hosted), applications the app owner creates in the dashboard (`docs/getting-started.md`), and the staging constant rather than URLs. The install steps name the release's version (checked by `.github/scripts/check_release.py`).
- Build with `zensical build --strict` from the repo root, after `pip install --require-hashes -r docs/requirements.txt` in a virtualenv (`.venv/`, gitignored, like `site/` and `.cache/`); strict fails on broken links and anchors. Zensical builds an empty site inside the Claude Code sandbox without an error, so run it outside. `zensical serve` previews it.
- Dependencies are hash-locked: `docs/requirements.txt` is generated from `docs/requirements.in` (the command is in its header) and installed with `--require-hashes`. The mike fork that works with Zensical (squidfunk/mike) isn't on PyPI, and hash checking refuses git URLs, so `docs/requirements-mike.txt` pins it by commit SHA and is installed with `--no-deps --no-build-isolation`, its dependencies and its build backend (hatchling) listed in `requirements.in`. Only publishing needs mike. Bump Zensical and mike together, regenerate the lock and rebuild.

Versions and publishing (`.github/workflows/docs.yml`):
- The SDKs share one version and one release tag (`1.2.0`, no `v`). mike keeps each version as a folder on the `gh-pages` branch, with `versions.json` for the theme's version selector and a root `index.html` redirecting to `latest`, the default.
- A pull request that touches the docs (`mkdocs.yml`, `docs/`, `pages-root/`, the SDK changelogs or the workflow) runs a strict build. A push to `main` publishes `unreleased` (at `/unreleased/`), the unreleased docs, titled *Latest (Unreleased)* in the version selector, with a banner (`docs/overrides/main.html`) that every version other than `latest` shows. A release tag publishes that version and moves `latest` to it, unless a newer release exists (a patch to an older line). Only `main` publishes `unreleased`. A manual run publishes the chosen ref as the release version it's given (empty means `unreleased`, from `main` only): for a release whose tag predates the docs, or to fix an old version's docs from a branch. 1.0.0 is published from the `docs-1.0` branch: this branch's docs with what 1.1.0 changed taken out (the `app_opened` event, and no 1.1.0 changelog entries); fix 1.0.0's docs there.
- Not a required check, so it has a `paths` filter (tag pushes ignore it). The publish job is the repo's only one with `contents: write`; it checks out without stored credentials, so the docs' dependencies never see the token, and only the final step pushes, plainly: a push that lost a race to another publish is refused and is re-run, never forced. Runs for the same ref queue; tags and manual versions have groups of their own, so a push to `main` can't cancel a release's publish.
- `latest` is a copied folder, not a symlink, because Cloudflare Pages doesn't follow symlinks.
- Only `latest` is for search engines. mike's `canonical_version: latest` (in `mkdocs.yml`) points every version's canonical URLs and sitemap there, and `pages-root/` holds the files for the site's root, outside every version folder: `robots.txt` (naming `latest`'s sitemap), Cloudflare's `_headers` (`noindex` on everything but `latest`, which a template can't do, since `latest` is a copy of a release's build) and `_redirects` (a 301 from `/` to `/latest/`), and a `404.html` (without one, Cloudflare Pages answers unknown paths with the root page and a 200). The publish job copies them onto `gh-pages` when it publishes `unreleased` or the release that becomes `latest`, so an older docs branch can't bring back old ones, and removes the ones it copied last time (listed in `.pages-root-files` there) that are gone; a ref without `pages-root/` leaves the root as it is. `latest` is built from `docs-1.0` until the next release, so keep its `pages-root/`, `mkdocs.yml` plugin setting, `docs/overrides/main.html`, `docs/assets/images/social.png` and front matter the same as here, and republish 1.0.0 after changing them. Accepted trade-off: `canonical_version` also bases every version's 404 page on `latest` (its styles, scripts, menu and search), so a dead link in `unreleased` or an older version leads into `latest`'s docs; keep `main` and `docs-1.0` on the same Zensical version, or those 404 pages lose their styling. Don't work around it in templates.
- Cloudflare Pages serves `gh-pages` through its Git integration (production branch `gh-pages`, no build command, output directory `/`, preview deployments off), with the custom domain docs.plingbuddy.com. That's set up in Cloudflare's dashboard, not in the repo.

## The backend

PlingBuddy is a notification service that Zaur Labs hosts for applications; "the backend" below is its Django code. App owners don't run it: they sign up in its dashboard, create their applications and connections there themselves, and find the application id on the application's settings page (backend issue #148 adds it there; until then it's only on the Identity verification page). Staging has its own accounts and applications, and access is granted on request (kontakt@zaur.dk); it's turned off for an app used in production. User-facing docs must say so.

It runs in two environments: production at `https://app.plingbuddy.com/`, the SDKs' default, and staging at `https://staging.plingbuddy.com/`. In user-facing docs, apps leave out `baseUrl` for production and pass the SDK's staging constant (`PlingBuddy.stagingUrl`, `STAGING_URL` in Kotlin) for staging; docs use those, not other URLs.

Its code lives in the sibling repo `../plingbuddy`, which has its own `CLAUDE.md`. It's a Django 6 / DRF app on Python 3.14. For SDK work it runs locally in Docker (`docker compose up`), with Postgres 18 and Redis, serving on `:8000`.

When an SDK change touches a payload or path, check the backend's `src/subscriptions/api/v1/sdk/` (serializers, views), `src/subscriptions/installations.py` and `src/subscriptions/models.py`, or for events `src/events/api/v1/sdk/` and `src/events/models.py`. Its OpenAPI schema is served at `/sdk/v1/schema/`, with Swagger UI at `/sdk/v1/docs/`.

Change the backend from its own session. A personal, gitignored `.claude/settings.local.json` can add `../plingbuddy` as an additional directory and deny `Edit` on it, plus `Read`/`Edit` of its `.env` files. That's local setup, not part of the repo, so don't count on it being there.

Data is nested as organization → application → recipient (a person) → subscription (a device; the SDK API calls it an installation). Each application has one connection per provider, `apple` (APNs) or `firebase` (FCM).

### SDK API contract

This is the behaviour of the backend's `main` plus the **Unreleased** entries in its `SDK_CHANGELOG.md`, which lists every SDK API change and what an SDK has to do about it; read it before changing a payload. `spec/api.md` says how the SDKs use it, and the conformance scenarios' fake backend models it. All SDK endpoints are under `/sdk/v1/`, take JSON, and answer plain `http` with a `301` to `https` without reading the body.

| Endpoint | Body | Answer |
|---|---|---|
| `PUT installations/<installation_id>/` | `application_id`, `installation_secret`, `revision`, `external_id` (required, may be `null`, at most 255 characters); optional `recipient`: `email`, `country`, `language`, `timezone`, `metadata`, `tags`, `notification_preference`; the device: `provider` (required), `provider_token`, `environment`, `is_subscribed`, `provider_data`, `app_version`, `operating_system`, `operating_system_version`, `device_properties`. Optional header `Authorization: Bearer <identity token>`. | 201 created (or a retry of the call that created it), 204 stored, 400 fields, 401/403 identity, 404, 409 `{"revision": <stored>}`, 429 |
| `POST installations/<installation_id>/delete-recipient/` | `application_id`, `installation_secret`, nothing else. Optional header `Authorization: Bearer <identity token>`. | 204 deleted, 400 fields, 401/403 identity (`403 identity_verification_required` for a user with an external id while the application doesn't verify identities), 404 (also a retry of a delete that went through), 429 |
| `POST events/notifications/` | `application_id`, `installation_id`, `installation_secret`, `events`: 1–100 of `notification_id`, `event_type` (`received`, `displayed`, `suppressed`, `opened`, `dismissed`), `occurred_at`, optional `reason` (at most 100 characters) | 204, no body |
| `POST events/devices/` | `application_id`, `installation_id`, `installation_secret`, `events`: 1–100 of `event_type` (`permission_granted`, `permission_provisional`, `permission_denied`, `app_opened`, `app_launched`, `app_resumed`, `token_refreshed`), `occurred_at`. The SDKs send `app_launched` at a process's first foreground and `app_resumed` at later ones, never `app_opened`, which is kept for older SDKs | 204, no body |

- **Credentials** are made on the device, once per install and scope (application and backend): `installation_id` a random UUID version 4, `installation_secret` 32 random bytes as unpadded base64url (43 characters of `[A-Za-z0-9_-]`), both from the cryptographic random source. The secret only goes in bodies. The changelog asks for the Keychain on iOS; the SDKs keep both in a state file that's never backed up instead (`docs/internal/design/native-brain.md` 4.1).
- **One idempotent call.** The `PUT` carries the whole state the device has to send: the user, what changed on their recipient, and the device. There are no recipient or subscription ids to store.
  - `revision` is 1 to 2^53 − 1, raised for every call the SDK starts (a check-in and the resend after a `201` included), the same only when retrying the same call after a timeout or an error. A `409` means an older attempt than the stored one; nothing was stored, so send the current state with the stored revision + 1.
  - A `201` for an installation used before means it was deleted and made again: send all of the user's data once more.
  - A `404`: the id isn't a version 4 UUID, or the installation exists and the secret isn't its own. Make new credentials and send the full state as a new installation.
  - Retry a network error, a timeout, a 5xx or a 429 (after its wait) with the same body and revision. A `400` is a programming error, not retried; recipient fields are nested in it, `{"recipient": {"tags": [...]}}`.
  - Check in once per process, at its first foreground, never on a background start such as a push waking the app.
- **`external_id`** is the user the app has now, sent with every call; `null` or `""` is anonymous, and a body without the key is a 400. In one call the backend signs the user in (an anonymous recipient takes the id if this device is its only one, otherwise the device moves to that user's recipient), switches users, or signs out (a new anonymous recipient).
- **`recipient`** carries only what changed:
  - JSON fields (`metadata`, `tags`) are merged into what's stored; a tag sent as `null` is removed, and `"tags": null` removes them all.
  - `""` clears `email`, `language` or `timezone`; `null` or `""` clears `country`. `null` for `email`, `language`, `timezone` or `metadata` is a 400.
  - Tags: at most 100, keys of 1 to 64 characters, values of at most 255, stored as text (`3` → `"3"`, `true` → `"true"`); a number with more than 15 digits is a 400. No NUL in `metadata`, `tags`, `device_properties` or `provider_data`.
  - `language` takes any language tag in any case (`da`, `pt-BR`, `zh_Hans`); only the language is stored, lowercased, with withdrawn codes mapped (`iw` → `he`, `in` → `id`, `tl` → `fil`) and `nb`, `nn`, `no` kept. `country` takes any ISO 3166-1 code (alpha-2, alpha-3 or numeric, any case) and stores alpha-2. `timezone` is an IANA name. An unknown language (`und` included), country (such as `419`) or timezone is ignored, not refused: the call succeeds and the stored value stays. SDKs send the device's values raw.
  - `notification_preference` is `"all"` or `"required"` (a user never told is `"all"`); anything else, `null` included, is a 400. It's the user's, like tags: the last call that sends one sets it. A logout, or a switch to a user the backend makes, carries the preference over; a move to an existing user takes that user's unless the call sends one. Campaigns are marked required or promotional, and a promotional one leaves out users who chose `"required"`.
- **The device:** `provider` (`apple` or `firebase`) can't change for an installation. `provider_token` is at most 1024 characters (APNs tokens stored lowercased); `null` says the device has none, and a device field left out keeps what's stored. `environment`, the APNs environment the token was issued in (`sandbox` or `production`), is required for `apple` and refused for `firebase`. Tokens are unique per application: any other row holding the token loses it, and a new installation whose token belongs to an imported device takes that device over, with its history.
- **Deleting the recipient** (GDPR erasure): deletes the recipient the installation is on in the backend, every device on it, their notifications and events. Idempotent in effect; a `404` counts as done. Before it, the SDK finishes or drops what's queued for the installation, so nothing arrives after it; afterwards it drops the installation's credentials, revision and queue, signs out, and the next `PUT` makes a new anonymous installation. The user's other devices aren't told: their next `PUT` makes their installation again (`201`).
- **Identity verification**, when the application turns it on: a user's recipient needs a token for that user on every call; an anonymous user, signing out and switching away from a user need none, and the events endpoints never do. With it off, the header is ignored.
  - `401 identity_token_required`, `401 identity_token_expired` (accepted until 30 minutes past `exp`), `401 identity_token_invalid`, `403 identity_mismatch`, each with `{"error", "error_code"}`.
  - The token is the app's backend's ES256 JWT with `iss` (the application id), `sub` (the external id) and `exp`, and no `aud`.
- **Errors** otherwise use DRF's field format, `{"<field>": ["<message>"]}`, with translatable messages, so SDKs key off the field name. An unknown `application_id`, or one whose organization was deleted, is `400 {"application_id": [...]}`.
- **Events** are history only; the installation's current state goes through the `PUT`. Both endpoints are optional.
  - A batch belongs to one installation. `occurred_at` is ISO 8601 with a timezone and is stored as given: the device's time when it happened.
  - `204` means stored, but events for a notification that wasn't sent to this installation are left out silently.
  - `400 {"installation_id": ["Installation not found."]}` for an unknown or foreign installation or a wrong secret, and `400 {"events": [...]}` for an empty batch, more than 100 or a malformed event. Nothing is stored and sending it again gets the same answer, so SDKs drop it. On a network error or a 5xx they keep it and try again.
  - Sending an event twice is harmless: the backend counts notifications, not events.
- **Rate limits:** every endpoint can answer `429 {"detail": …}` with `Retry-After` in whole seconds, and nothing in a refused call is stored.
  - The installation call and the events calls are counted per installation and secret, so calls with a wrong secret don't use up the device's budget; those are limited per installation id on their own. Every endpoint is also limited per client IP (per /64 for IPv6).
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
- Android: a check that the conformance scenarios match `spec/conformance/generate_scenarios.py`, then the Android SDK's Robolectric tests (conformance scenarios included) and a build of its example, from `android/`; then the Flutter plugin's tests through the Flutter example's composite build.
- iOS: on the newest available iOS runtime's first iPhone by name, booted first and with parallel testing off (xcodebuild's own clone of the simulator has hung without booting):
  - the root Swift package's tests (conformance scenarios included), and builds of both products, `PlingBuddyExtension` with `APPLICATION_EXTENSION_API_ONLY`;
  - the Flutter plugin's `RunnerTests`, built with CocoaPods through the Flutter example, which takes the SDK pods from the repository root.

They run on Blacksmith runners (`blacksmith-*` labels): Ubuntu 24.04 for Changes, Flutter and Android, macOS 26 for iOS.

When it runs:
- On every pull request to `main`, every push to `main`, and manually (`workflow_dispatch`).
- Flutter, Android, iOS and CodeRabbit are required checks on `main` (the "Require checks" ruleset). A workflow skipped by a `paths` filter never reports its checks and blocks the PR, so the workflow has no `paths` filter.
- Instead, `Changes` diffs the PR against its base (a push against `before`) and the test jobs run only when something changed that can affect them: under `flutter/`, `android/` or `ios/` other than Markdown, `Package.swift` and the root podspecs, anything under `spec/` (its Markdown is the behaviour the tests check), or the workflow itself. Otherwise they're skipped, which a required check counts as passed.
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

## Releases

`.github/workflows/release.yml` publishes a release when its tag (`1.2.0`, no `v`) is pushed; `docs.yml` publishes its docs on the same tag. Every SDK has the release's version.

Cutting a release:
1. In one pull request, to `main`, or to `release-X.Y` for a patch to an older line: bump the version in every file `check_release.py` lists, and give each SDK's `CHANGELOG.md` a section for it starting `Released YYYY-MM-DD.`
2. Before merging, run `python3 .github/scripts/check_release.py <version>`, and `docs/internal/real-push-checklist.md` on an Android device and an iPhone.
3. After the merge, tag the release pull request's merge commit by its SHA, not the branch, which may have moved on, and push the tag (outside the sandbox): `git fetch`, `git tag <version> <merge commit>`, check it with `git log -1 <version>`, then `git push origin <version>`.
4. Approve the `release` and `pub.dev` environments when the run asks. Maven Central takes 10 to 60 minutes from upload until `repo1.maven.org` serves it.
5. Check the result: the POM on `repo1.maven.org`, the version on pub.dev, a scratch Swift package resolving `exact: "<version>"` from GitHub, the GitHub release, and the new version in docs.plingbuddy.com's version selector, with `latest` on it unless it's a patch to an older line.
6. A failed job is re-run, never retagged (below).

How the workflow does it:
- **Check:** the tag must be on `main`, or on its own line's release branch (`release-1.1` for `1.1.x`, cut from the line's last tag) for a patch to an older line. Both are protected by rulesets, and the `release-*` one also restricts creating and deleting them, since the branch is what vouches for the code. `.github/scripts/check_release.py <version>` must pass: every file naming the version names this one (the Gradle `version`, the Flutter plugin's Maven dependency, the three podspecs, the plugin's `Package.swift` `exact:`, the pubspec, the Flutter example's Podfile `:tag`, and the docs' install steps), and each changelog has a section for it starting `Released YYYY-MM-DD.` A tag that fails the check can't be moved or deleted, so the fix is the next patch version.
- **Tests:** the whole `unittests.yml`, called with `workflow_call`, on the tagged commit.
- **Maven Central** (environment `release`, with required reviewers, secrets `MAVEN_CENTRAL_USERNAME`/`MAVEN_CENTRAL_PASSWORD`, a Central Portal user token, and `SIGNING_KEY`/`SIGNING_KEY_PASSWORD`, an ASCII-armoured GPG key): asks the Central Portal whether the version is published (not `repo1.maven.org`, which lags up to an hour, and a second upload is refused), validates the Gradle wrapper jar (as the Android test job does on every pull request), and runs, with Gradle's dependency verification (`android/gradle/verification-metadata.xml`) refusing any plugin or library whose checksum changed, `publishAndReleaseToMavenCentral`. The `Maven Central sync` job then waits until `repo1.maven.org` serves the POM, because the Flutter plugin depends on it; a timeout re-runs only that job. The jobs restore no cache, so nothing a pull request's run wrote reaches the job with the secrets.
- **pub.dev** (environment `pub.dev`, `id-token: write`): automated publishing exchanges GitHub's OIDC token, so there's no stored pub.dev credential; the package's admin page (the package belongs to the verified publisher `plingbuddy.com`) allows this repository's push events for tags matching `{{version}}`, requiring that environment, and not `workflow_dispatch`. pub.dev takes a package's first version only by hand, so 1.1.0 was published with `flutter pub publish` from `flutter/`; the job, which skips with a warning while the package doesn't exist, publishes every version since.
- **Runners:** `maven-central` (the signing key and Central token), `pub-dev` (the OIDC token) and `github-release` (a token that writes contents) run on GitHub's `ubuntu-24.04` with `actions/checkout`, so no third party's runner holds a publishing credential; the other jobs run on Blacksmith, like CI. In `pub-dev`, `setup-dart` mints the token last, since it exports `PUB_TOKEN` to every later step.
- **iOS** uploads nothing: Swift Package Manager and the root podspecs' `:git` source read the tag.
- **GitHub release**, with the changelogs' sections as notes, last.
- **Settings outside the repository:** the `release` and `pub.dev` environments allow only tags matching `[0-9]*.[0-9]*.[0-9]*` (no branches), so no other workflow run can ask for the signing key or the OIDC token, and each deployment waits for a required reviewer. *Prevent self-review* is off, because one maintainer both pushes the tag and approves; turn it on once a second person can approve.
- **Action pinning:** GitHub's setting that requires every action to be pinned to a full commit SHA is off. It also applies to the actions an action calls, and `subosito/flutter-action` (v2.23.0, the latest) calls `actions/cache@v5` by tag, so with it on every job that sets up Flutter fails, in CI and in releases. Turn it on only after replacing that action, for example with a local composite action that pins `actions/cache` itself.
- Each publish step skips a version that's already out, so a failed run is re-run, never retagged; on Maven Central, only once the Portal shows the deployment as published. Tags can't be moved or deleted (a ruleset) and a published release can't change (immutable releases), so a broken release is fixed with a new patch version.

## Claude Code settings

`.claude/settings.json` enables the Bash sandbox and has no hooks. Its network proxy refuses SSH to GitHub, so `git push` has to run outside the sandbox.

Each SDK's guidance (commands, architecture, testing patterns, accepted trade-offs) is a rule in `.claude/rules/`, loaded when Claude Code works on matching files through its `paths` frontmatter: `android.md` for `android/**` and `spec/**`, `ios.md` for `ios/**`, `Package.swift`, the root podspecs and `spec/**`, `flutter.md` for `flutter/**`. Keep each rule current as its SDK changes, and widen its `paths` when files elsewhere start belonging to it. A path in a rule is relative to its SDK's directory unless it starts with a top-level folder of the repository.

`AGENTS.md` at the root is for other coding agents, such as Codex, which don't read these files by themselves: it points to this file and to each rule with its paths and a one-line summary. Update its table when a rule is added, renamed or gets other paths.

## Kept out of git

`.gitignore` excludes:
- APNs keys and certificates (`*.p8`, `*.p12`, `*.cer`, `*.mobileprovision`).
- Firebase config (`google-services.json`, `GoogleService-Info.plist`).
- Android signing files.
- `.env` and `.env.*`, except `.env.example`, which can be committed.

The example apps need these locally to get real push tokens, but never commit them. `.claude/settings.local.json` and `.claude/worktrees/` are ignored too.
