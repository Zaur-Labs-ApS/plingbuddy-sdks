# PlingBuddy Flutter SDK

The Flutter plugin `plingbuddy` registers a device with PlingBuddy, the notification service hosted by Zaur Labs, keeps it in sync, and reports what happens to the service's notifications. App owners don't run the service: they create their application in the PlingBuddy dashboard and pass its application id to the SDK.

The work is done by the PlingBuddy SDKs for Android (`../android`) and iOS (`../ios`); the plugin forwards each call to them. It supports iOS 15+ (APNs) and Android 7.0 (API 24)+ (Firebase Cloud Messaging).

## Documentation

How to install and use the SDK is on [docs.plingbuddy.com](https://docs.plingbuddy.com/latest/flutter/), with the docs for every released version. Their source is [`docs/flutter/`](../docs/flutter/) in this repository.

## License

MIT, see [LICENSE](LICENSE).
