import Foundation

/// The device's language, region and time zone. A value the device can't detect is nil.
struct DeviceLocale: Equatable {
  var language: String?
  var region: String?
  var timezone: String?
}

/// What the brain asks of the platform: the facts it sends, the push token and
/// the permission. The iOS implementation is the platform glue; tests and the
/// conformance runner pass fakes.
@MainActor
protocol DevicePlatform: AnyObject {
  /// The backend's `provider`: `apple` on iOS.
  var provider: String { get }
  /// The backend's `operating_system`: `ios`.
  var operatingSystem: String { get }
  func permissionStatus() async -> PermissionStatus
  /// The push token as lowercase hex; may take a while. The brain gives up after 15 s.
  func pushToken() async -> String?
  /// Prompts if the system still can, or offers the system Settings; answers the permission afterwards.
  func askForPermission(_ settingsPrompt: SettingsPrompt?) async -> PermissionStatus
  func appVersion() -> String
  func operatingSystemVersion() -> String
  /// The APNs environment, `sandbox` or `production`.
  func apnsEnvironment() -> String?
  func deviceLocale() -> DeviceLocale
  /// Starts telling the brain when the app comes to the foreground or goes to
  /// the background. Called once, at the first `initialize`; an app already
  /// in the foreground is reported right away, before this returns, so the
  /// launch's check-in goes with the first sync. `onEventsQueued` asks for a
  /// round after the platform queued events of its own.
  func startLifecycle(onForeground: @escaping () -> Void, onBackground: @escaping () -> Void, onEventsQueued: @escaping () -> Void)
}
