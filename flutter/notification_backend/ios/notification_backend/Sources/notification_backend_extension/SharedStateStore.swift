import Foundation

/// What the app's Notification Service Extension needs to know about this
/// device's registration with the notification service: the application, the
/// service's URL and the device's subscription.
public struct SharedState: Equatable {
  public let applicationId: String
  /// The service's root URL, with a trailing slash.
  public let baseUrl: String
  public let subscriptionId: String

  /// Creates the state for the subscription `subscriptionId` of the
  /// application `applicationId` on the service at `baseUrl`.
  public init(applicationId: String, baseUrl: String, subscriptionId: String) {
    self.applicationId = applicationId
    self.baseUrl = baseUrl
    self.subscriptionId = subscriptionId
  }
}

/// Keeps the `SharedState` in the App Group's `UserDefaults`, so the app's
/// Notification Service Extension can read what the app wrote. The plugin
/// writes it whenever the subscription changes; apps don't use it directly.
///
/// The App Group id is the `NotificationBackendAppGroup` key in each target's
/// Info.plist, the app's and the extension's.
public final class SharedStateStore {
  /// The Info.plist key holding the App Group id.
  public static let appGroupInfoPlistKey = "NotificationBackendAppGroup"

  /// The whole state is one dictionary under one key. A single key is written
  /// atomically, so the extension never reads a new application id with an
  /// old subscription id while the app is writing.
  static let stateKey = "notification_backend_shared_state"

  private static let logLock = NSLock()
  /// Whether the missing App Group container was logged, so an app with a
  /// broken setup logs it once per process rather than on every write.
  static var loggedUnavailableContainer = false

  private let defaults: UserDefaults

  /// Creates a store on `defaults`; tests pass a throwaway suite.
  init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  /// Returns the store for the App Group named in `bundle`'s Info.plist, or
  /// nil if there's none.
  ///
  /// No `NotificationBackendAppGroup` key means the app has no extension, so
  /// that's quiet. A key whose group this process can't open (the App Groups
  /// entitlement or the provisioning profile lacks it) is a setup mistake and
  /// is logged once.
  public static func forAppGroup(in bundle: Bundle = .main) -> SharedStateStore? {
    forAppGroup(
      bundle.object(forInfoDictionaryKey: appGroupInfoPlistKey) as? String,
      containerURL: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) },
      log: { NSLog("%@", $0) }
    )
  }

  /// `forAppGroup(in:)` with the Info.plist value, the container lookup and
  /// the logger passed in, for tests.
  static func forAppGroup(
    _ appGroup: String?,
    containerURL: (String) -> URL?,
    log: (String) -> Void
  ) -> SharedStateStore? {
    guard let appGroup = appGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !appGroup.isEmpty else {
      return nil
    }
    // UserDefaults(suiteName:) succeeds without the entitlement too, but then
    // writes to a store only this process sees, so check the container.
    guard containerURL(appGroup) != nil, let defaults = UserDefaults(suiteName: appGroup) else {
      logLock.lock()
      defer { logLock.unlock() }
      if !loggedUnavailableContainer {
        loggedUnavailableContainer = true
        log(
          "notification_backend: can't open the App Group \(appGroup) from \(appGroupInfoPlistKey); "
            + "add it to the App Groups capability of both the app and its notification service extension"
        )
      }
      return nil
    }
    return SharedStateStore(defaults: defaults)
  }

  /// Returns the stored state, or nil if there's none or it can't be read.
  public func read() -> SharedState? {
    guard
      let stored = defaults.dictionary(forKey: Self.stateKey),
      let applicationId = stored["application_id"] as? String,
      let baseUrl = stored["base_url"] as? String,
      let subscriptionId = stored["subscription_id"] as? String
    else {
      return nil
    }
    return SharedState(applicationId: applicationId, baseUrl: baseUrl, subscriptionId: subscriptionId)
  }

  /// Stores `state`, or removes the stored state if it's nil, for example
  /// when the device has no subscription.
  public func write(_ state: SharedState?) {
    guard let state else {
      defaults.removeObject(forKey: Self.stateKey)
      return
    }
    defaults.set(
      [
        "application_id": state.applicationId,
        "base_url": state.baseUrl,
        "subscription_id": state.subscriptionId,
      ],
      forKey: Self.stateKey
    )
  }
}
