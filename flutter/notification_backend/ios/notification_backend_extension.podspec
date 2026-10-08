#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint notification_backend_extension.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'notification_backend_extension'
  s.version          = '0.0.1'
  s.summary          = 'Notification Service Extension helper for the notification_backend Flutter plugin.'
  s.description      = <<-DESC
Handles pushes from the notification service hosted by Zaur Labs in an app's
Notification Service Extension, and reads the ids the notification_backend
plugin shares with it through an App Group. Doesn't depend on Flutter.
                       DESC
  s.homepage         = 'https://github.com/Zaur-Labs-ApS/notification-sdks'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = 'Zaur Labs ApS'
  s.source           = { :path => '.' }
  # The same files the Swift package's notification-backend-extension product
  # builds. Flutter installs only notification_backend.podspec; apps add this
  # pod to their extension target in the Podfile.
  s.source_files = 'notification_backend/Sources/notification_backend_extension/**/*.swift'
  s.platform = :ios, '15.0'
  s.swift_version = '5.9'

  # Extensions may only link code that avoids app-only APIs.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'APPLICATION_EXTENSION_API_ONLY' => 'YES' }

  # Declares the App Group UserDefaults access, and the `received` event the
  # extension sends (Other Usage Data, for app functionality and analytics).
  s.resource_bundles = {'notification_backend_extension_privacy' => ['notification_backend/Sources/notification_backend_extension/PrivacyInfo.xcprivacy']}
end
