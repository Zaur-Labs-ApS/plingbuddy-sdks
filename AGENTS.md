# AGENTS.md

Client SDKs for PlingBuddy, the notification service Zaur Labs hosts. The guidance for this repository is written for Claude Code, in the files below. They're the only copy, so read them instead of guessing, and keep them current when your work makes them wrong. This file only says where to look.

## Always read first

`CLAUDE.md` at the repository root covers the whole repository:
- **Layout:** the brain lives in the native SDKs (`android/` in Kotlin, `ios/` in Swift with the root `Package.swift`); `flutter/` is a thin translation layer over their JSON `Bridge`; `spec/` holds the shared specs and the conformance scenarios both native SDKs run.
- **The backend:** a hosted Django service in the sibling repo `../plingbuddy`. Change it only from its own session.
- **The SDK API contract:** the installations API (`PUT /sdk/v1/installations/<id>/` and the events endpoints) and the push payloads.
- **Developer docs:** the versioned docs site in `docs/` (published to docs.plingbuddy.com), which every user-facing SDK change updates.
- **CI:** the `Changes` job and the Flutter, Android and iOS jobs, and how to run them locally with `act`.
- **What's kept out of git:** APNs keys, Firebase config, signing files, `.env`. Never commit them.

## Then read the rule for the SDK you're working on

Claude Code loads these by path; you have to open them yourself. Read every rule whose paths match a file you change.

| Rule | Read it when you work on | What it covers |
|---|---|---|
| `.claude/rules/android.md` | `android/**`, `spec/**`, `docs/android/**` | The Android SDK: Gradle commands and JDK version, the example app and a local backend, the architecture (`Brain`, state file, sync engine, backend client, events, platform glue, bridge, notifications), testing patterns (Robolectric, conformance runner, fakes), accepted trade-offs. |
| `.claude/rules/ios.md` | `ios/**`, `Package.swift`, `*.podspec`, `spec/**`, `docs/ios/**` | The iOS SDK: `xcodebuild` and simulator commands, the CocoaPods example, the two modules (`PlingBuddySDK`, `PlingBuddyExtension`), Swift concurrency and state file specifics, APNs and the notification delegate, testing patterns, accepted trade-offs. |
| `.claude/rules/flutter.md` | `flutter/**`, `docs/flutter/**` | The Flutter plugin: `flutter` and plugin test commands, running the example, how the plugin is wired to the native SDKs, the channel architecture and the iOS notification delegate, testing patterns, accepted trade-offs. |

A path in a rule is relative to its SDK's folder (`android/`, `ios/` or `flutter/`), unless it starts with a top-level folder of the repository, such as `spec/` or `docs/`. Commands in a rule run from that folder, unless the rule says otherwise.

## Also worth knowing

- What the SDKs do is specified in `spec/` (`api.md`, `bridge.md`, `event-queue.md`, `conformance/`), and the design is `docs/internal/design/native-brain.md`. A behaviour change updates the spec and, where it's brain behaviour, a conformance scenario that both SDKs run.
- The Android and iOS SDKs have the same modules under the same names: a change to one usually needs the same change in the other.
- Each rule's **Accepted trade-offs** section lists deliberate choices; don't report or "fix" them.
- The tests fake the backend, FCM and APNs. `docs/internal/real-push-checklist.md` is the manual check on real devices before a release.
