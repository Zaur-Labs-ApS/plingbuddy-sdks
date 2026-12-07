# plingbuddy-sdks

Client SDKs for PlingBuddy, the hosted notification service. They register a device with the service, keep it in sync, and report what happens to the service's notifications on the device. App owners don't run the service: they create their application in the PlingBuddy dashboard and pass its application id to the SDK.

| SDK | Path | Platforms |
|---|---|---|
| PlingBuddy Android SDK (Kotlin, `com.plingbuddy:plingbuddy-android`) | [`android`](android) | Android 7.0+ (FCM) |
| PlingBuddy iOS SDK (Swift, `PlingBuddySDK` and `PlingBuddyExtension`) | [`ios`](ios), with the Swift package's manifest at the root | iOS 15+ (APNs) |
| PlingBuddy Flutter SDK (plugin `plingbuddy`), built on the two above | [`flutter`](flutter) | iOS, Android |

The native SDKs do the work. Framework SDKs such as the Flutter plugin translate their calls into commands of the native SDKs' `Bridge`. What every SDK does is specified in [`spec`](spec): the API, the bridge, the event queue's format and the conformance scenarios both native SDKs run. The design behind it is [`docs/internal/design/native-brain.md`](docs/internal/design/native-brain.md).

How to install and use each SDK, and the data it sends, is on [docs.plingbuddy.com](https://docs.plingbuddy.com/), versioned with the SDKs; the source is [`docs/`](docs). The Android SDK is on Maven Central, the Flutter plugin on pub.dev, and the iOS SDK is installed from this repository with Swift Package Manager or CocoaPods (`:git`). `.github/workflows/release.yml` publishes a release when its tag is pushed.

## Development

Pull requests to `main` run `.github/workflows/unittests.yml`:
- **Flutter:** analysis and the Dart tests.
- **Android:** the Android SDK's tests and example, and the Flutter plugin's Android tests.
- **iOS:** the Swift package's tests and builds, and the Flutter plugin's iOS tests on a simulator.

The docs site is built with [Zensical](https://zensical.org/) from `mkdocs.yml` and `docs/`. To preview it:

```sh
python3 -m venv .venv && .venv/bin/pip install --require-hashes -r docs/requirements.txt
.venv/bin/zensical serve
```

Before a release, `docs/internal/real-push-checklist.md` covers what the tests' fakes can't: real devices, FCM and APNs. Commands for running them locally are in each SDK's guide for Claude Code, in `.claude/rules/` (`android.md`, `ios.md`, `flutter.md`).

## License

MIT, see [LICENSE](LICENSE).
