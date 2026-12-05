import Foundation

/// Where the state file and the event queue live (`docs/internal/design/native-brain.md` 4.1).
///
/// With an App Group (the `PlingBuddyAppGroup` key in the target's Info.plist),
/// they're in its container, so the app and its Notification Service Extension
/// share them; otherwise in the app's Application Support. The file names hold
/// the host app's bundle id, so two apps sharing one App Group don't share state.
public struct StateLocation {
  /// The Info.plist key holding the App Group id.
  public static let appGroupInfoPlistKey = "PlingBuddyAppGroup"
  static let stateDirectoryName = "plingbuddy_state"
  static let eventDirectoryName = "plingbuddy_events"

  public let stateFile: URL
  public let eventDirectory: URL
  /// The state file in Application Support, which moves into the App Group once the app has one.
  public let fileToMove: URL?
  /// The event queue in Application Support, whose events move into the App Group with the state file.
  public let eventDirectoryToMove: URL?

  private static let logLock = NSLock()
  static var loggedUnavailableContainer = false

  /// The location for this process: the app's, or the extension's, which
  /// reads its host app's bundle id from its containing app. Nil when there's
  /// nowhere to keep it, such as an extension without a usable App Group.
  public static func current(bundle: Bundle = .main) -> StateLocation? {
    let isExtension = bundle.bundleURL.pathExtension == "appex"
    let hostBundleId = isExtension
      ? Bundle(url: bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent())?.bundleIdentifier
      : bundle.bundleIdentifier
    return resolve(
      appGroup: bundle.object(forInfoDictionaryKey: appGroupInfoPlistKey) as? String,
      hostBundleId: hostBundleId ?? "app",
      isExtension: isExtension,
      containerURL: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) },
      applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
      log: { NSLog("%@", $0) })
  }

  /// `current(bundle:)` with its lookups passed in, for tests.
  static func resolve(
    appGroup: String?,
    hostBundleId: String,
    isExtension: Bool,
    containerURL: (String) -> URL?,
    applicationSupport: URL?,
    log: (String) -> Void
  ) -> StateLocation? {
    let fileName = "plingbuddy_state-\(hostBundleId).json"
    let supportFile = applicationSupport?.appendingPathComponent(stateDirectoryName, isDirectory: true).appendingPathComponent(fileName)
    if let group = appGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
      if let container = containerURL(group) {
        return StateLocation(
          stateFile: container.appendingPathComponent(stateDirectoryName, isDirectory: true).appendingPathComponent(fileName),
          eventDirectory: container.appendingPathComponent(eventDirectoryName, isDirectory: true)
            .appendingPathComponent(hostBundleId, isDirectory: true),
          fileToMove: isExtension ? nil : supportFile,
          eventDirectoryToMove: isExtension ? nil : applicationSupport?.appendingPathComponent(eventDirectoryName, isDirectory: true))
      }
      // UserDefaults(suiteName:) would succeed without the entitlement too; the container tells.
      logLock.lock()
      if !loggedUnavailableContainer {
        loggedUnavailableContainer = true
        log("plingbuddy: can't open the App Group \(group) from \(appGroupInfoPlistKey); add it to the App Groups capability of both the app and its notification service extension")
      }
      logLock.unlock()
    }
    guard !isExtension, let supportFile, let applicationSupport else { return nil }
    return StateLocation(
      stateFile: supportFile,
      eventDirectory: applicationSupport.appendingPathComponent(eventDirectoryName, isDirectory: true),
      fileToMove: nil,
      eventDirectoryToMove: nil)
  }
}

/// Reads the state file without the brain, for the extension and the
/// in-app reporters. The brain's `StateStore`, in `PlingBuddySDK`, writes it.
public enum StateFile {
  /// The state in `file`, or nil when there's none or it can't be read.
  public static func read(_ file: URL) -> State? {
    guard let data = try? Data(contentsOf: file), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return nil
    }
    return StateCodec.decode(json)
  }
}

/// What the one-shot event reporters need to send events: an installation the
/// backend accepted, with its credentials and scope.
public struct EventCredentials: Equatable {
  public let applicationId: String
  /// The service's root URL, with a trailing slash.
  public let baseUrl: String
  public let installationId: String
  public let installationSecret: String
  /// Whether a deletion of the installation's recipient is pending. Events are
  /// then stamped with the installation but not sent: nothing may reach the
  /// backend under it after the delete, and once it's deleted, the stamp marks
  /// them as another installation's, to remove.
  public let deletionPending: Bool

  /// Creates the credentials of an accepted installation of the application
  /// `applicationId` on the service at `baseUrl`.
  public init(applicationId: String, baseUrl: String, installationId: String, installationSecret: String, deletionPending: Bool = false) {
    self.applicationId = applicationId
    self.baseUrl = baseUrl
    self.installationId = installationId
    self.installationSecret = installationSecret
    self.deletionPending = deletionPending
  }

  /// The credentials in `state`, or nil while its installation was never accepted.
  public static func from(_ state: State?) -> EventCredentials? {
    guard let state, state.isAccepted else { return nil }
    return EventCredentials(
      applicationId: state.applicationId, baseUrl: state.baseUrl, installationId: state.installationId,
      installationSecret: state.installationSecret, deletionPending: state.deletion != nil)
  }
}
