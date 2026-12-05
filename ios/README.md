# PlingBuddy iOS SDK

Registers an iOS app's devices with PlingBuddy, the notification service hosted by Zaur Labs, keeps them in sync, and reports what happens to the service's notifications. App owners don't run the service: they create their application in the PlingBuddy dashboard and pass its application id to the SDK.

The SDK is written in Swift and has no framework dependency. It needs iOS 15 or later. Framework SDKs (the Flutter plugin in `../flutter`) are built on top of it. It has two modules:
- `PlingBuddySDK` for the app;
- `PlingBuddyExtension`, small enough for the app's Notification Service Extension.

## Documentation

How to install and use the SDK is on [docs.plingbuddy.com](https://docs.plingbuddy.com/latest/ios/), with the docs for every released version. Their source is [`docs/ios/`](../docs/ios/) in this repository.

## License

MIT, see [LICENSE](../LICENSE).
