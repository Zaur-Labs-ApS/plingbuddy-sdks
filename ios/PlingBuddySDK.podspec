Pod::Spec.new do |s|
  s.name             = 'PlingBuddySDK'
  s.version          = '1.1.0'
  s.summary          = 'The PlingBuddy iOS SDK.'
  s.description      = <<-DESC
Registers an iOS app's devices with PlingBuddy, the notification service
hosted by Zaur Labs, keeps them in sync and reports notification events.
                       DESC
  s.homepage         = 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = 'Zaur Labs ApS'
  s.source           = { :path => '.' }
  # The same sources the root Package.swift builds.
  s.source_files     = 'Sources/PlingBuddySDK/**/*.swift'
  s.dependency 'PlingBuddyExtension'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.9'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  # The privacy manifest declares what the SDK collects by itself once
  # initialize runs; whoever makes it send another field must add it there.
  s.resource_bundles = { 'PlingBuddySDK_privacy' => ['Sources/PlingBuddySDK/PrivacyInfo.xcprivacy'] }
end
