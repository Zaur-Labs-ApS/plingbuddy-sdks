import Foundation

@testable import PlingBuddySDK

/// The device the scenarios describe (`spec/conformance/README.md`, *given.platform*).
@MainActor
final class FakePlatform: DevicePlatform {
  let provider = "apple"
  let operatingSystem = "ios"

  var inForeground = true
  var anchor: String? = "device-a"
  private var permission = PermissionStatus.notDetermined
  private var promptAnswer = PermissionStatus.granted
  private var token: String? = "push-token-1"
  /// Milliseconds before the token source answers, or nil for never.
  private var tokenDelay: Int64? = 0
  private var reportedAppVersion = "1.2.3"
  private var reportedOperatingSystemVersion = "15"
  private var environment: String? = "production"
  private var locale = DeviceLocale()
  private var onForeground: (() -> Void)?
  private var onBackground: (() -> Void)?
  private let clock: FakeClock
  private let activity: Activity

  init(given: [String: Any]?, clock: FakeClock, activity: Activity) {
    self.clock = clock
    self.activity = activity
    apply(given)
  }

  /// Changes the facts `json` names.
  func apply(_ json: [String: Any]?) {
    guard let json else { return }
    if let value = json["inForeground"] as? Bool { inForeground = value }
    if let value = json["permission"] as? String, let status = PermissionStatus(rawValue: value) { permission = status }
    if let value = json["promptAnswer"] as? String, let status = PermissionStatus(rawValue: value) { promptAnswer = status }
    if json.keys.contains("token") { token = json["token"] as? String }
    if let value = json["tokenDelay"] { tokenDelay = (value as? String) == "never" ? nil : (value as? NSNumber)?.int64Value }
    if let value = json["appVersion"] as? String { reportedAppVersion = value }
    if let value = json["osVersion"] as? String { reportedOperatingSystemVersion = value }
    if json.keys.contains("anchor") { anchor = json["anchor"] as? String }
    if json.keys.contains("apnsEnvironment") {
      // The aps-environment entitlement: development is the sandbox; anything else, or none, production.
      environment = (json["apnsEnvironment"] as? String) == "development" ? "sandbox" : "production"
    }
    if let value = json["locale"] as? [String: Any] {
      locale = DeviceLocale(language: value["language"] as? String, region: value["region"] as? String, timezone: value["timezone"] as? String)
    }
  }

  /// A new process: the lifecycle isn't started until its first `initialize`.
  func newProcess(inForeground: Bool) {
    self.inForeground = inForeground
    onForeground = nil
    onBackground = nil
  }

  func foreground() {
    inForeground = true
    onForeground?()
  }

  func background() {
    inForeground = false
    onBackground?()
  }

  var facts: (appVersion: String, operatingSystemVersion: String, environment: String?) { (reportedAppVersion, reportedOperatingSystemVersion, environment) }

  func permissionStatus() async -> PermissionStatus {
    activity.bump()
    return permission
  }

  func pushToken() async -> String? {
    activity.bump()
    guard let tokenDelay else {
      try? await clock.sleep(milliseconds: Int64.max / 2)
      return nil
    }
    do { try await clock.sleep(milliseconds: tokenDelay) } catch { return nil }
    return token
  }

  func askForPermission(_ settingsPrompt: SettingsPrompt?) async -> PermissionStatus {
    activity.bump()
    if permission == .notDetermined { permission = promptAnswer }
    return permission
  }

  func appVersion() -> String { reportedAppVersion }
  func operatingSystemVersion() -> String { reportedOperatingSystemVersion }
  func apnsEnvironment() -> String? { environment }
  func deviceLocale() -> DeviceLocale { locale }

  func startLifecycle(onForeground: @escaping () -> Void, onBackground: @escaping () -> Void, onEventsQueued: @escaping () -> Void) {
    self.onForeground = onForeground
    self.onBackground = onBackground
    if inForeground { onForeground() }
  }
}
