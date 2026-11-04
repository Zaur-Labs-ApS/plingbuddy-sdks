import PlingBuddyExtension
import UIKit
import UserNotifications

/// The PlingBuddy SDK: registers this device with PlingBuddy, the notification
/// service Zaur Labs hosts, and keeps it in sync.
///
/// Call `initialize` at launch, in `application(_:didFinishLaunchingWithOptions:)`,
/// forward the APNs callbacks, then call `askForPermission` when the app wants
/// to offer notifications. Every call returns as soon as its change is saved
/// on the device; the SDK sends it itself, again later if the service can't be
/// reached. Nothing throws: errors go to the system log and to the
/// `setErrorListener` listener.
public enum PlingBuddy {
  /// PlingBuddy's production service, the default base URL.
  public static let productionUrl = "https://app.plingbuddy.com/"

  /// PlingBuddy's staging service, for trying an app against test data.
  public static let stagingUrl = "https://staging.plingbuddy.com/"

  private static let reporter = ErrorReporter(post: { work in DispatchQueue.main.async(execute: work) })
  private static let holder = BrainHolder()

  /// Starts the SDK, or applies new values when called again.
  ///
  /// - Parameters:
  ///   - configuration: The application id, and optionally the base URL,
  ///     foreground presentation, the locale switch and an identity token provider.
  ///   - externalId: The app's signed-in user, as `login` without a token; nil keeps the stored user.
  ///   - recipientData: Fields of the user's recipient; only fields that differ from before are sent.
  ///   - deviceProperties: JSON values about the device, sent in full; nil keeps the stored ones.
  @MainActor
  public static func initialize(
    _ configuration: Configuration, externalId: String? = nil, recipientData: RecipientData? = nil, deviceProperties: [String: Any]? = nil
  ) {
    NotificationCenterDelegate.installIfNeeded(on: UNUserNotificationCenter.current())
    guard let brain = holder.brain ?? makeBrain() else { return }
    holder.anchor = UIDevice.current.identifierForVendor?.uuidString
    brain.initialize(configuration, externalId: externalId, recipientData: recipientData, deviceProperties: deviceProperties)
  }

  /// The app's signed-in user, with an identity token for them when the application verifies identities.
  public static func login(_ externalId: String, identityToken: String? = nil) {
    brainOrReport()?.login(externalId, identityToken: identityToken)
  }

  /// No user any more: a signed-in device moves to a new anonymous recipient.
  public static func logout() {
    brainOrReport()?.logout()
  }

  /// Sets fields of the current user's recipient; an empty string clears a field.
  public static func setRecipientData(_ recipientData: RecipientData) {
    brainOrReport()?.setRecipientData(recipientData)
  }

  /// Sets which notifications the current user wants: all of them, or only the
  /// required ones. It belongs to the user, so the last call from any of their
  /// devices sets it. A login from anonymous doesn't send the device's choice,
  /// so an existing user keeps theirs; call this again after `login` to apply it.
  public static func setNotificationPreference(_ preference: NotificationPreference) {
    brainOrReport()?.setNotificationPreference(preference)
  }

  /// Sets tags of the current user's recipient: text, numbers or true/false by key.
  public static func setTags(_ tags: [String: Any]) {
    brainOrReport()?.setTags(tags)
  }

  /// Removes tags of the current user's recipient.
  public static func removeTags(_ keys: [String]) {
    brainOrReport()?.removeTags(keys)
  }

  /// Replaces the device's properties, JSON values sent in full on every update.
  public static func setDeviceProperties(_ properties: [String: Any]) {
    brainOrReport()?.setDeviceProperties(properties)
  }

  /// Prompts for notification permission if iOS still can, or offers the
  /// system Settings when it was denied. Answers whether notifications are allowed afterwards.
  @MainActor
  public static func askForPermission(settingsPrompt: SettingsPrompt? = nil) async -> Bool {
    await brainOrReport()?.askForPermission(settingsPrompt) ?? false
  }

  /// The notification permission, without prompting.
  @MainActor
  public static func permissionStatus() async -> PermissionStatus {
    await brainOrReport()?.permissionStatus() ?? .notDetermined
  }

  /// The APNs token as hex, only while notifications are allowed.
  @MainActor
  public static func pushToken() async -> String? {
    await brainOrReport()?.pushToken()
  }

  /// Erases the current user's recipient on the service, with all their
  /// devices, notifications and events, for the app's "delete my account". It
  /// can't be undone. Once deleted, the device forgets the user and their
  /// data, and is anonymous.
  ///
  /// The deletion is saved on the device and sent until the service answers it
  /// for good, also after a relaunch. Calls made meanwhile are applied after
  /// it. A signed-in user can only be deleted when the application verifies
  /// identities.
  ///
  /// - Returns: How the first attempt ended: `.deleted`, `.pending` (the SDK
  ///   keeps trying) or `.refused` (reported to the error listener).
  @MainActor
  public static func deleteRecipient() async -> DeletionOutcome {
    await requestDeletion().value
  }

  /// `deleteRecipient()` without waiting: the deletion is saved before it returns. For the bridge.
  static func requestDeletion() -> DeletionWaiter {
    brainOrReport()?.deleteRecipient() ?? DeletionWaiter(answered: .refused)
  }

  /// Receives every error the SDK reports, on the main thread; nil removes the listener.
  public static func setErrorListener(_ listener: ((PlingBuddyError) -> Void)?) {
    reporter.listener = listener
  }

  // MARK: - Platform hooks

  /// Forward from `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
  public static func didRegisterForRemoteNotifications(deviceToken: Data) {
    let token = IOSPlatform.tokenString(from: deviceToken)
    onMainActor { holder.platform?.completeTokenRequests(with: token) }
  }

  /// Forward from `application(_:didFailToRegisterForRemoteNotificationsWithError:)`.
  public static func didFailToRegisterForRemoteNotifications(error: Error) {
    onMainActor { holder.platform?.failTokenRequests(error) }
  }

  /// For an app that sets its own `UNUserNotificationCenter` delegate after
  /// `initialize`, which replaces the SDK's. Call it first in that delegate's
  /// `willPresent`: for the service's notifications it calls
  /// `completionHandler` with the configured foreground choice and returns
  /// true. For any other it returns false without calling it.
  public static func handleWillPresent(
    _ notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) -> Bool {
    handleWillPresent(NotificationSnapshot(notification), withCompletionHandler: completionHandler)
  }

  static func handleWillPresent(
    _ notification: NotificationSnapshot, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) -> Bool {
    guard notification.notificationId != nil else { return false }
    onMainActor { completionHandler(AppNotificationEvents.shared.willPresent(notification)) }
    return true
  }

  /// Like `handleWillPresent`, for that delegate's `didReceive`: for a
  /// response to the service's notifications it reports the tap, calls
  /// `completionHandler` and returns true; for any other it returns false.
  public static func handleDidReceive(_ response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) -> Bool {
    handleDidReceive(NotificationSnapshot(response.notification), actionIdentifier: response.actionIdentifier, withCompletionHandler: completionHandler)
  }

  static func handleDidReceive(_ notification: NotificationSnapshot, actionIdentifier: String, withCompletionHandler completionHandler: @escaping () -> Void) -> Bool {
    guard notification.notificationId != nil else { return false }
    onMainActor {
      AppNotificationEvents.shared.didReceive(notification, actionIdentifier: actionIdentifier)
      completionHandler()
    }
    return true
  }

  /// For framework wrappers: installs the SDK's notification delegate now, at
  /// launch, instead of at `initialize`, so a tap that launched the app
  /// reaches it. A delegate in the slot for which `leavingAlone` answers true
  /// (Flutter's app delegate, which passes the calls on to plugins itself) is
  /// left in place, now and at `initialize`, and the wrapper answers through
  /// `handleWillPresent` and `handleDidReceive` instead.
  @MainActor
  public static func installNotificationDelegate(leavingAlone: @escaping (UNUserNotificationCenterDelegate) -> Bool) {
    NotificationCenterDelegate.leavesAlone = leavingAlone
    NotificationCenterDelegate.installIfNeeded(on: UNUserNotificationCenter.current())
  }

  private static func brainOrReport() -> Brain? {
    if let brain = holder.brain { return brain }
    reporter.report(.notInitialized, "Call initialize before using the SDK")
    return nil
  }

  @MainActor
  private static func makeBrain() -> Brain? {
    guard let location = StateLocation.current() else {
      reporter.report(.storageError, "There's no place to keep the SDK's state")
      return nil
    }
    let queue = EventQueue.at(location)
    let reporter = reporter
    let platform = IOSPlatform(reportPermissionError: { reporter.report(.permissionError, $0) })
    let store = StateStore(
      file: location.stateFile, fileToMove: location.fileToMove, eventDirectoryToMove: location.eventDirectoryToMove, queue: queue,
      readAnchor: { holder.anchor }, reportStorageError: { reporter.report(.storageError, $0) })
    let brain = Brain(
      store: store, queue: queue, platform: platform, client: BackendClient(transport: URLSessionTransport(), clock: SystemClock()),
      reporter: reporter, clock: SystemClock())
    holder.set(brain: brain, platform: platform)
    // A state that couldn't be read before the first unlock after a reboot is read once it can.
    holder.protectedDataObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        holder.anchor = UIDevice.current.identifierForVendor?.uuidString
        brain.protectedDataBecameAvailable()
      }
    }
    return brain
  }
}

/// The process's one brain and its platform, readable from any thread.
private final class BrainHolder {
  private let lock = NSLock()
  private var storedBrain: Brain?
  private var storedPlatform: IOSPlatform?
  private var storedAnchor: String?
  var protectedDataObserver: NSObjectProtocol?

  var brain: Brain? { lock.lock(); defer { lock.unlock() }; return storedBrain }
  var platform: IOSPlatform? { lock.lock(); defer { lock.unlock() }; return storedPlatform }

  /// The device anchor, `identifierForVendor`, read on the main thread and
  /// kept here so the state store can read it under its own lock from any thread.
  var anchor: String? {
    get { lock.lock(); defer { lock.unlock() }; return storedAnchor }
    set { lock.lock(); storedAnchor = newValue; lock.unlock() }
  }

  func set(brain: Brain, platform: IOSPlatform) {
    lock.lock()
    storedBrain = brain
    storedPlatform = platform
    lock.unlock()
  }
}

/// The bridge's operations, forwarded to `PlingBuddy`.
@MainActor
final class PlingBuddyBridgeTarget: BridgeTarget {
  func initialize(_ configuration: Configuration, externalId: String?, recipientData: RecipientData?, deviceProperties: [String: Any]?) {
    PlingBuddy.initialize(configuration, externalId: externalId, recipientData: recipientData, deviceProperties: deviceProperties)
  }
  func login(_ externalId: String, identityToken: String?) { PlingBuddy.login(externalId, identityToken: identityToken) }
  func logout() { PlingBuddy.logout() }
  func setRecipientData(_ recipientData: RecipientData) { PlingBuddy.setRecipientData(recipientData) }
  func setNotificationPreference(_ preference: NotificationPreference) { PlingBuddy.setNotificationPreference(preference) }
  func setTags(_ tags: [String: Any]) { PlingBuddy.setTags(tags) }
  func removeTags(_ keys: [String]) { PlingBuddy.removeTags(keys) }
  func setDeviceProperties(_ properties: [String: Any]) { PlingBuddy.setDeviceProperties(properties) }
  func deleteRecipient() -> DeletionWaiter { PlingBuddy.requestDeletion() }
  func askForPermission(_ settingsPrompt: SettingsPrompt?) async -> Bool { await PlingBuddy.askForPermission(settingsPrompt: settingsPrompt) }
  func permissionStatus() async -> PermissionStatus { await PlingBuddy.permissionStatus() }
  func pushToken() async -> String? { await PlingBuddy.pushToken() }
  func setErrorListener(_ listener: ((PlingBuddyError) -> Void)?) { PlingBuddy.setErrorListener(listener) }
}

extension Bridge {
  private static var sharedBridge: Bridge?

  /// The process-wide bridge, made on first use; only framework wrappers use it.
  public static var shared: Bridge {
    if let sharedBridge { return sharedBridge }
    let bridge = Bridge(target: PlingBuddyBridgeTarget(), clock: SystemClock())
    sharedBridge = bridge
    return bridge
  }
}
