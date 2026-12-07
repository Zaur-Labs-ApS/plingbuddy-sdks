Pod::Spec.new do |s|
  s.name             = 'PlingBuddyExtension'
  s.version          = '1.1.0'
  s.summary          = 'Notification Service Extension helper of the PlingBuddy iOS SDK.'
  s.description      = <<-DESC
Handles pushes from PlingBuddy, the hosted notification service,
in an app's Notification Service Extension, and holds the state file and event
queue the app and its extension share.
                       DESC
  s.homepage         = 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = 'Zaur Labs ApS'
  # CocoaPods trunk takes no new pods, so apps add these with :git and the
  # release's tag; CocoaPods finds podspecs only at the repository root.
  s.source           = { :git => 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git', :tag => s.version.to_s }
  s.source_files     = 'ios/Sources/PlingBuddyExtension/**/*.swift'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.9'
  # Extensions may only link code that avoids app-only APIs.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'APPLICATION_EXTENSION_API_ONLY' => 'YES' }
  s.resource_bundles = { 'PlingBuddyExtension_privacy' => ['ios/Sources/PlingBuddyExtension/PrivacyInfo.xcprivacy'] }
end
