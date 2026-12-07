---
description: "The PlingBuddy iOS SDK in Swift: register devices over APNs, keep users and data in sync, and report what happens to notifications. iOS 15 or later."
---

# iOS SDK

The PlingBuddy iOS SDK registers your app's devices with PlingBuddy, keeps them in sync, and reports what happens to the service's notifications. It's written in Swift, uses APNs directly, and has no other dependencies.

It has two modules:

- `PlingBuddySDK`, for the app;
- `PlingBuddyExtension`, small enough for the app's optional [Notification Service Extension](notifications.md#notification-service-extension).

It needs iOS 15 or later.

Before you install it, create your app's application in the PlingBuddy dashboard and add its Apple connection; [Getting started](../getting-started.md) walks through it.

## Install

### Swift Package Manager

In Xcode, choose *File → Add Package Dependencies…*, enter `https://github.com/Zaur-Labs-ApS/plingbuddy-sdks`, and add the `PlingBuddySDK` product to your app's target. Or, in a `Package.swift`:

```swift title="Swift (Package.swift)"
dependencies: [
    .package(url: "https://github.com/Zaur-Labs-ApS/plingbuddy-sdks", from: "1.1.0"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "PlingBuddySDK", package: "plingbuddy-sdks"),
    ]),
]
```

The `PlingBuddyExtension` product is for the [Notification Service Extension](notifications.md#notification-service-extension).

### CocoaPods

The SDK isn't on the CocoaPods trunk, which takes no new pods, so add both pods from the repository at the release's tag:

```ruby title="Ruby (Podfile)"
target 'MyApp' do
  use_frameworks!
  pod 'PlingBuddySDK', :git => 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git', :tag => '1.1.0'
  pod 'PlingBuddyExtension', :git => 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git', :tag => '1.1.0'
end
```

`PlingBuddySDK` needs `PlingBuddyExtension` at the same version, so list both, with the same tag. To update, change both tags and run `pod update PlingBuddySDK PlingBuddyExtension`.

## Next steps

1. [Setup](setup.md): the Push Notifications capability, starting the SDK and asking for permission.
2. [Users and data](users-and-data.md): signing users in and out, and the data you can send about them.
3. [Notifications](notifications.md): notifications while the app is open, your own notification delegate, and the Notification Service Extension.
4. [Privacy](privacy.md): what the SDK collects, for your App Store privacy details.
