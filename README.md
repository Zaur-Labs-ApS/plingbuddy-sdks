# notification-sdks

Client SDKs for the notification backend, the notification service Zaur Labs hosts for applications. They register a device and its push token with the service, keep them in sync, and report what happens to the service's notifications on the device.

| SDK | Path | Platforms |
|---|---|---|
| Flutter plugin `notification_backend` | [`flutter/notification_backend`](flutter/notification_backend) | iOS (APNs), Android (FCM) |

See each SDK's README for setup, usage and the data it sends.

## Development

Pull requests to `main` run the unit tests in `.github/workflows/unittests.yml`: Flutter, Android (Robolectric) and iOS (XCTest on a simulator). Commands for running them locally are in each SDK's `CLAUDE.md`.

## License

MIT, see [LICENSE](LICENSE).
