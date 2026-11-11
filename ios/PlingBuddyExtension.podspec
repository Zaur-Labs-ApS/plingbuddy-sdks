Pod::Spec.new do |s|
  s.name             = 'PlingBuddyExtension'
  s.version          = '1.0.0'
  s.summary          = 'Notification Service Extension helper of the PlingBuddy iOS SDK.'
  s.description      = <<-DESC
Handles pushes from PlingBuddy, the notification service hosted by Zaur Labs,
in an app's Notification Service Extension, and holds the state file and event
queue the app and its extension share.
                       DESC
  s.homepage         = 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = 'Zaur Labs ApS'
  s.source           = { :path => '.' }
  s.source_files     = 'Sources/PlingBuddyExtension/**/*.swift'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.9'
  # Extensions may only link code that avoids app-only APIs.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'APPLICATION_EXTENSION_API_ONLY' => 'YES' }
  s.resource_bundles = { 'PlingBuddyExtension_privacy' => ['Sources/PlingBuddyExtension/PrivacyInfo.xcprivacy'] }
end
