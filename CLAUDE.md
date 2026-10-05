# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository layout

Client SDKs for the notification backend, one directory per platform/framework. Currently only `flutter/notification_backend/` exists (a Flutter plugin with native Android and iOS code); it has its own `CLAUDE.md` with commands and architecture.

The server these SDKs talk to lives in the sibling repo `../notification-backend` (Python, has its own `CLAUDE.md`). The SDK endpoints are under `/sdk/v1/subscriptions/`; check the backend when changing request payloads or paths.

## CI

`.github/workflows/unittests.yml` runs on PRs to `main` with three jobs: Flutter (analyze + Dart tests for the plugin and the example app), Android (Robolectric unit tests via Gradle) and iOS (XCTest on a simulator). Flutter is pinned via `FLUTTER_VERSION` in the workflow, and all paths are relative to `flutter/notification_backend`. Actions are pinned by commit SHA with the version in a trailing comment; keep that style when bumping.

The workflow can be run locally with [act](https://github.com/nektos/act); `.actrc` (gitignored) sets the amd64 container architecture and a pinned `catthehacker/ubuntu` image. The iOS job can't run under act.

## Claude Code hooks

`.claude/hooks/guard-git-push.sh` blocks `git push` everywhere except cloud sessions on a non-main branch without force. It matches any Bash command whose text contains `git` followed later by `push` as words, so even reading the hook by filename with `cat` (`guard-git-push.sh`) gets blocked; use the Read tool for it. The same goes for a commit message containing "push": write the message to a file and use `git commit -F <file>`.

## Secrets kept out of git

`.gitignore` excludes APNs keys/certificates (`*.p8`, `*.p12`, `*.cer`, `*.mobileprovision`), Firebase config (`google-services.json`, `GoogleService-Info.plist`), Android signing files and `.env*`. The example apps need these locally to get real push tokens, but never commit them.
