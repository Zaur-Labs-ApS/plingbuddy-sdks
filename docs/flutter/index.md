---
description: "The PlingBuddy Flutter plugin: push notifications for iOS and Android apps built with Flutter, on the native PlingBuddy SDKs. Flutter 3.41 or later."
---

# Flutter SDK

The Flutter plugin `plingbuddy` registers your app's devices with PlingBuddy, keeps them in sync, and reports what happens to the service's notifications. The work is done by the PlingBuddy SDKs for [iOS](../ios/index.md) and [Android](../android/index.md); the plugin forwards each call to them.

- On iOS it uses APNs directly, with no Firebase.
- On Android it uses Firebase Cloud Messaging (FCM).

The SDK:

- asks the user for notification permission. If the user turned notifications off for good, it offers to open the app's settings instead.
- registers this install of the app with the service, and keeps its push token, permission, app and OS versions and data in sync. Every call returns once its change is saved on the device (see [Concepts](../concepts.md#every-call-is-saved-first)).
- knows the app's signed-in user, and moves the device between users when they sign in and out.
- shows the service's notifications on Android, where they arrive as data messages that Android doesn't show by itself. See [Android setup](android-setup.md#android-notifications).
- ships a helper for an optional iOS Notification Service Extension. See [iOS setup](ios-setup.md#notification-service-extension).
- reports what happens to the service's notifications and to the device. See [Events](events.md).

It needs Flutter 3.41 or later (Dart 3.11), and runs on iOS 15+ and Android 7.0 (API 24)+; the Android app has to compile against API 35 or higher with JDK 17 or later. On other platforms every call reports an `unsupported_platform` error (see [Errors](errors.md)) and does nothing else.

Before you install it, create your app's application in the PlingBuddy dashboard and add its Apple and Firebase connections; [Getting started](../getting-started.md) walks through it.

## Install

Add the plugin from pub.dev, at the version these pages describe:

```sh title="Shell"
flutter pub add plingbuddy:1.1.0
```

On Android that's all: the plugin gets the Android SDK from Maven Central.

On iOS, the plugin needs iOS 15, and new Flutter apps start at iOS 13, so set the Runner target's *Minimum Deployments* to iOS 15.0 in Xcode, whichever way the app gets the SDK. It gets the iOS SDK through Swift Package Manager when the app has Flutter's Swift Package Manager support turned on (`flutter config --enable-swift-package-manager`). With CocoaPods, Flutter's default, also set the Podfile's platform to iOS 15 and add the SDK's two pods to the `Runner` target, since they aren't on the CocoaPods trunk, at the plugin's version:

```ruby title="Ruby (ios/Podfile)"
platform :ios, '15.0'

target 'Runner' do
  use_frameworks!

  pod 'PlingBuddySDK', :git => 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git', :tag => '1.1.0'
  pod 'PlingBuddyExtension', :git => 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git', :tag => '1.1.0'
  flutter_install_all_ios_pods File.dirname(File.realpath(__FILE__))
end
```

When you update the plugin, change both tags to its new version.

!!! warning "Flutter 3.41.7 with Xcode 27.2"
    With CocoaPods, this combination fails to build any Flutter app for iOS, with or without the plugin. Flutter's own pod declares iOS 13.0, below what Xcode 27.2 supports, and `lipo -verify_arch` rejects the simulator build's architectures. It's a Flutter issue. Until a Flutter release fixes it, raise the pods' deployment target to iOS 15 and leave x86_64 out of their simulator builds: in the `post_install` block at the end of your Podfile, which Flutter's template adds, add the `target.build_configurations.each` loop below after `flutter_additional_ios_build_settings(target)`. Keep anything else you added to the block; a Podfile can have only one. A pod that ships no arm64 simulator slice can't be built for the simulator this way. With the loop, the template's block reads:

    ```ruby title="Ruby (ios/Podfile)"
    post_install do |installer|
      installer.pods_project.targets.each do |target|
        flutter_additional_ios_build_settings(target)
        target.build_configurations.each do |config|
          if config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'].to_f < 15.0
            config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
          end
          config.build_settings['EXCLUDED_ARCHS[sdk=iphonesimulator*]'] = 'x86_64'
        end
      end
    end
    ```

## Next steps

1. [iOS setup](ios-setup.md) and [Android setup](android-setup.md): what each platform needs.
2. [Usage](usage.md): starting the SDK and asking for permission.
3. [Users and data](users-and-data.md): signing users in and out, and the data you can send about them.
4. [Privacy](privacy.md): what the SDK collects, for your store listings.
