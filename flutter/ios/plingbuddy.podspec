#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint plingbuddy.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'plingbuddy'
  s.version          = '1.1.0'
  s.summary          = 'iOS side of the PlingBuddy Flutter plugin.'
  s.description      = <<-DESC
Forwards the PlingBuddy Flutter plugin's calls to the PlingBuddy iOS SDK,
which registers the device with PlingBuddy, the hosted notification
service.
                       DESC
  s.homepage         = 'https://github.com/Zaur-Labs-ApS/plingbuddy-sdks'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = 'Zaur Labs ApS'
  s.source           = { :path => '.' }
  s.source_files     = 'plingbuddy/Sources/plingbuddy/**/*.swift'
  s.dependency 'Flutter'
  # Not on CocoaPods trunk, which takes no new pods: the host app's Podfile adds
  # it with :git and the release's tag (the example with a path). The same
  # version as the plugin, which is only tested with it. It ships the privacy
  # manifests: the plugin itself collects nothing.
  s.dependency 'PlingBuddySDK', s.version.to_s
  s.platform = :ios, '15.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.9'
end
