---
name: review-branch
description: Review the current branch of the notification SDKs against main for correctness and concurrency bugs, backend contract mismatches, repo conventions, and stale docs, privacy manifests or missing tests. Use when a piece of work is finished, before reporting it as done, or when asked to review the branch.
---

# Review the branch

Review everything the current branch changes compared with `main`, in this repo (`notification-sdks`), and report verified findings. One reviewer subagent reads the change; you verify each finding yourself before reporting it.

## 1. Collect the change

- `git merge-base main HEAD`, then `git diff <base>` (committed and uncommitted changes together) and `git log --oneline <base>..HEAD`.
- `git status --short`, then `git ls-files --others --exclude-standard` for the untracked files, which `git diff` leaves out. Read them; they're part of the change, so add them to the changed files the reviewer gets.
- If the diff is empty and there are no untracked files, say so and stop.
- Note which platforms it touches: Dart (`lib/`, `test/`), Android (`android/`), iOS (`ios/`, `example/ios/RunnerTests/`), docs (`*.md`, `PrivacyInfo.xcprivacy`), CI (`.github/`).
- Read both `CLAUDE.md` files (repo root and `flutter/notification_backend/`). Their **Accepted trade-offs** list what reviews must not raise again.

## 2. Run one reviewer

Start one `general-purpose` subagent. Give it the base commit, the list of changed files, the paths of both `CLAUDE.md` files, and the brief below. Ask it to read the full changed files, not just the diff, and to return findings only, each with: file and line, a one-sentence defect, a concrete failure scenario (inputs or state → wrong result), its severity (`high`, `medium`, `low`), the area, and a suggested fix. Tell it not to edit anything and not to report style preferences that no rule below asks for.

The brief, covering four areas:

**Correctness and concurrency**
- Bugs, wrong branches, off-by-one, null handling, errors swallowed or thrown where the docs say otherwise.
- Races: Dart's serial write queue (`_enqueue`) and what runs outside it, coalescing flags, unawaited futures; Android main thread vs background threads and executors, answers posted to the main thread; iOS `@MainActor`, `DispatchQueue`s, locks, completion handlers called exactly once.
- Cross-process state: the iOS app and its Notification Service Extension share an App Group (no file lock may be held there while suspended: `0xdead10cc`); Android's messaging service may run in a fresh process without Flutter.
- Failure and retry handling: what is retried, what is dropped, whether a failure can lose data or repeat a non-idempotent request (anonymous recipient register, token-less subscription register).
- Data integrity on disk: atomic writes, durability before rename, cleanup of partial files, path traversal from names that come over the method channel.
- Anything that sends, deletes or retries: can it loop, duplicate where duplicates aren't harmless, or delete the wrong thing?

**Backend contract**
- The backend is the sibling repo `../notification-backend` (read only; never edit it). Compare payloads, paths and status handling with its `SDK_CHANGELOG.md` (Unreleased entries included), `src/subscriptions/api/v1/sdk/`, `src/events/api/v1/sdk/` and the models, and with the contract in the root `CLAUDE.md`.
- Field names, required vs optional fields, `null` vs `""`, the 400s keyed by field name (key off the field, never the message text), 200 vs 201, 204 with no body, batch limits.
- Push payload handling (`notification_id`, data-only FCM, APNs `mutable-content`).

**Repo conventions** (from the user's instructions and the plugin's `CLAUDE.md`)
- Full-word names, no single letters or cryptic abbreviations, no own variables named after built-ins (framework conventions like `id`, `self`, `event` in JS handlers are fine).
- Minimal comments: only for why, constraints, workarounds and edge cases, never restating the code. Docstrings on public code, written for someone who doesn't know the codebase.
- Dart, Kotlin and Swift implementations of the same thing behave the same (shared formats, status rules, defaults, texts).
- The plugin's own rules in its `CLAUDE.md`, e.g. every change of the subscription id goes through `_enqueue`, new per-recipient keys go into `_idKeys`, iOS sources are listed for both CocoaPods and Swift Package Manager, the example app's fake platform implements every platform method.
- Commit subjects are `<type>: <lowercase comment>` with types `feat`, `bug`, `chore`, `refactor`, `docs`, `test`, `style`, `perf`, and no AI attribution.

**Docs, privacy and tests**
- Both `CLAUDE.md` files still describe how the code works after the change (architecture, channel methods, testing patterns, contract table), and nothing they say is now wrong.
- User docs (`flutter/notification_backend/README.md`) don't suggest app owners run the backend, and don't invent its production URL.
- `PrivacyInfo.xcprivacy` (plugin and extension) declares any data the SDK now sends by itself, and any new required-reason API.
- New behaviour has tests on each platform it touches, including the failure paths; tests use the existing fakes (`FakeBackend`, `FakeNotificationBackendPlatform`, the Kotlin and Swift fakes) rather than the network.

## 3. Verify every finding yourself

For each finding the reviewer returns:
- Open the code at the cited lines and follow the path it describes. Check the claimed failure scenario can really happen: trace callers, threads and the backend's actual answer.
- Drop it if it's wrong, if it's already handled elsewhere, if it's a matter of taste no rule asks for, or if it's listed under **Accepted trade-offs** in either `CLAUDE.md`.
- When a test would settle it cheaply, run it: `flutter test` from `flutter/notification_backend`; Gradle and `xcodebuild` as in the plugin's `CLAUDE.md` (outside the sandbox).
- Mark each kept finding **confirmed** (you traced or reproduced it) or **plausible** (likely, but not demonstrated), and say which.

## 4. Report

- Present the kept findings as a **numbered list**, most severe first. Each item: severity, `file:line`, the defect in one sentence, the failure scenario, and the suggested fix. Add confirmed/plausible.
- After the list, one line on what you dropped and why (e.g. "3 dropped: 2 accepted trade-offs, 1 not reachable"), so the user knows the review wasn't empty by accident.
- If nothing survives, say that plainly.
- **Don't fix anything.** The user picks which findings to fix. If they decide a finding is deliberate, add it to the **Accepted trade-offs** of the relevant `CLAUDE.md` once they confirm, so it isn't raised again.
