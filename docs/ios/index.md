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

The SDK isn't published yet, so the app builds it from a checkout of the `plingbuddy-sdks` repository. With CocoaPods, add both pods with a path:

```ruby title="Ruby (Podfile)"
target 'MyApp' do
  use_frameworks!
  pod 'PlingBuddySDK', :path => 'path/to/plingbuddy-sdks/ios'
  pod 'PlingBuddyExtension', :path => 'path/to/plingbuddy-sdks/ios'
end
```

The repository's root is also a Swift package with the products `PlingBuddySDK` and `PlingBuddyExtension`, which Xcode can add as a local package.

## Next steps

1. [Setup](setup.md): the Push Notifications capability, starting the SDK and asking for permission.
2. [Users and data](users-and-data.md): signing users in and out, and the data you can send about them.
3. [Notifications](notifications.md): notifications while the app is open, your own notification delegate, and the Notification Service Extension.
4. [Privacy](privacy.md): what the SDK collects, for your App Store privacy details.
