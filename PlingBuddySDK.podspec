Pod::Spec.new do |s|
  s.name             = 'PlingBuddySDK'
  s.version          = '1.1.0'
  s.summary          = 'The PlingBuddy iOS SDK.'
  s.description      = <<-DESC
Registers an iOS app's devices with PlingBuddy, the hosted notification
service, keeps them in sync and reports notification events.
                       DESC
  s.homepage         = 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = 'Zaur Labs ApS'
  # CocoaPods trunk takes no new pods, so apps add these with :git and the
  # release's tag; CocoaPods finds podspecs only at the repository root.
  s.source           = { :git => 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git', :tag => s.version.to_s }
  # The same sources the root Package.swift builds.
  s.source_files     = 'ios/Sources/PlingBuddySDK/**/*.swift'
  s.dependency 'PlingBuddyExtension', s.version.to_s
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.9'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  # The privacy manifest declares what the SDK collects by itself once
  # initialize runs; whoever makes it send another field must add it there.
  s.resource_bundles = { 'PlingBuddySDK_privacy' => ['ios/Sources/PlingBuddySDK/PrivacyInfo.xcprivacy'] }
end
