#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint notification_backend.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'notification_backend'
  s.version          = '0.0.1'
  s.summary          = 'A new Flutter plugin project.'
  s.description      = <<-DESC
A new Flutter plugin project.
                       DESC
  s.homepage         = 'http://example.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Your Company' => 'email@example.com' }
  s.source           = { :path => '.' }
  s.source_files = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.9'

  # The privacy manifest declares only what the SDK collects by itself once
  # init() runs: the push token, app and OS versions, subscription state and
  # APNs environment. Whoever makes the SDK send another field automatically
  # must add it there. Data the app passes in (externalId, RecipientData,
  # SubscriptionData) is the app owner's to declare. The plugin doesn't track
  # and uses no required-reason APIs. See
  # https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  s.resource_bundles = {'notification_backend_privacy' => ['Resources/PrivacyInfo.xcprivacy']}
end
