#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint notification_backend.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'notification_backend'
  s.version          = '0.0.1'
  s.summary          = 'iOS side of the notification_backend Flutter plugin.'
  s.description      = <<-DESC
Asks for notification permission and hands the APNs token, OS version and APNs
environment to the notification_backend Flutter plugin, which registers the
device with the notification service hosted by Zaur Labs.
                       DESC
  s.homepage         = 'https://github.com/Zaur-Labs-ApS/notification-sdks'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = 'Zaur Labs ApS'
  s.source           = { :path => '.' }
  # The same files the Swift package in notification_backend/ builds, so
  # CocoaPods and Swift Package Manager apps get identical code. The
  # extension's sources are compiled in too, since the plugin writes the state
  # the extension reads; in the Swift package that's a target dependency.
  # Without it, an app that doesn't add the extension pod couldn't build.
  s.source_files = [
    'notification_backend/Sources/notification_backend/**/*.swift',
    'notification_backend/Sources/notification_backend_extension/**/*.swift',
  ]
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.9'

  # The privacy manifest declares only what the SDK collects by itself once
  # init() runs: the push token, app and OS versions, subscription state and
  # APNs environment, and the notification and device events (Product
  # Interaction and Other Usage Data, also for analytics). Whoever makes the SDK send another field automatically
  # must add it there. Data the app passes in (externalId, RecipientData,
  # SubscriptionData) is the app owner's to declare. The plugin doesn't track.
  # Its one required-reason API is UserDefaults in the App Group it shares
  # with the app's notification service extension (reason 1C8F.1). See
  # https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  s.resource_bundles = {'notification_backend_privacy' => ['notification_backend/Sources/notification_backend/PrivacyInfo.xcprivacy']}
end
