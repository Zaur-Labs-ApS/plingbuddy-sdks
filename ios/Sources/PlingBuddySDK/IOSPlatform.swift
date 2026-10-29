import PlingBuddyExtension
import UIKit
import UserNotifications

/// The parts of `UNUserNotificationCenter` the SDK uses, so tests can replace it.
@MainActor
protocol NotificationAuthorizing {
  /// Returns whether, and how, the user has authorized notifications.
  func authorizationStatus() async -> UNAuthorizationStatus
  /// Shows the system prompt if the user hasn't answered it yet and returns whether notifications are authorized.
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
  /// Returns the app's notifications in Notification Center.
  func deliveredNotificationSnapshots() async -> [NotificationSnapshot]
}

extension UNUserNotificationCenter: NotificationAuthorizing {
  func authorizationStatus() async -> UNAuthorizationStatus {
    await notificationSettings().authorizationStatus
  }

  func deliveredNotificationSnapshots() async -> [NotificationSnapshot] {
    await deliveredNotifications().map(NotificationSnapshot.init)
  }
}

/// The brain's `DevicePlatform` on iOS: APNs tokens, the notification
/// permission and its Settings alert, the app's and the OS's versions, the
/// APNs environment, the device's locale and the app's lifecycle.
@MainActor
final class IOSPlatform: DevicePlatform {
  let provider = "apple"
  let operatingSystem = "ios"

  // APNs never answers while offline, so a registration older than the brain's 15 s timeout is made again.
  private static let staleRegistration: TimeInterval = 15

  private let notificationCenter: NotificationAuthorizing
  private let registerForRemoteNotifications: () -> Void
  private let reportPermissionError: (String) -> Void
  private let now: () -> Date
  private let isInBackground: () -> Bool
  private var pendingTokenRequests: [UUID: CheckedContinuation<String?, Never>] = [:]
  private var registrationStartedAt: Date?
  private var pendingSettingsPrompts: [CheckedContinuation<Void, Never>] = []
  private var observers: [NSObjectProtocol] = []

  /// - Parameter reportPermissionError: Reports a failed prompt or APNs registration, by the error's type only.
  init(
    notificationCenter: NotificationAuthorizing = UNUserNotificationCenter.current(),
    registerForRemoteNotifications: @escaping () -> Void = { UIApplication.shared.registerForRemoteNotifications() },
    reportPermissionError: @escaping (String) -> Void = { _ in },
    now: @escaping () -> Date = Date.init,
    isInBackground: @escaping () -> Bool = { UIApplication.shared.applicationState == .background }
  ) {
    self.notificationCenter = notificationCenter
    self.registerForRemoteNotifications = registerForRemoteNotifications
    self.reportPermissionError = reportPermissionError
    self.now = now
    self.isInBackground = isInBackground
  }

  func permissionStatus() async -> PermissionStatus {
    Self.permissionStatus(await notificationCenter.authorizationStatus())
  }

  /// Asks APNs for the token. Requests made while one is waiting share its
  /// registration and its answer; one that's been waiting longer than the
  /// brain's 15 s timeout is made again. A request whose caller gives up
  /// (the brain's timeout cancels it) stops waiting right away.
  func pushToken() async -> String? {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        pendingTokenRequests[id] = continuation
        let stale = registrationStartedAt.map { now().timeIntervalSince($0) >= Self.staleRegistration } ?? true
        if pendingTokenRequests.count == 1 || stale {
          registrationStartedAt = now()
          registerForRemoteNotifications()
        }
      }
    } onCancel: {
      Task { @MainActor in self.pendingTokenRequests.removeValue(forKey: id)?.resume(returning: nil) }
    }
  }

  /// Answers the waiting token requests: the APNs callbacks the app forwards.
  func completeTokenRequests(with token: String?) {
    registrationStartedAt = nil
    let requests = pendingTokenRequests
    pendingTokenRequests.removeAll()
    requests.values.forEach { $0.resume(returning: token) }
  }

  /// The APNs registration failed: reported, and the waiting requests get no token.
  func failTokenRequests(_ error: Error) {
    reportPermissionError("Registering for remote notifications failed: \(type(of: error))")
    completeTokenRequests(with: nil)
  }

  /// Prompts for permission if the user hasn't been asked yet, or was only
  /// given provisional (quiet) delivery. If they denied it, shows an alert
  /// offering the app's notification settings.
  func askForPermission(_ settingsPrompt: SettingsPrompt?) async -> PermissionStatus {
    switch await notificationCenter.authorizationStatus() {
    case .notDetermined, .provisional:
      do {
        _ = try await notificationCenter.requestAuthorization(options: [.alert, .sound, .badge])
      } catch {
        reportPermissionError("Asking for notification permission failed: \(type(of: error))")
      }
    case .denied:
      await showSettingsPrompt(settingsPrompt)
    default:
      break
    }
    return await permissionStatus()
  }

  func appVersion() -> String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

  func operatingSystemVersion() -> String { UIDevice.current.systemVersion }

  /// `sandbox` for a development `aps-environment` entitlement (every simulator build), otherwise `production`.
  func apnsEnvironment() -> String? {
    #if targetEnvironment(simulator)
      return "sandbox"
    #else
      let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
      return Self.apnsEnvironment(fromProvisioningProfile: profile) == "development" ? "sandbox" : "production"
    #endif
  }

  /// The user's first preferred language, not `Locale.current`'s, which falls
  /// back to the app's development language when the app isn't translated
  /// into the user's; the region set in Settings; the time zone.
  func deviceLocale() -> DeviceLocale {
    let region: String?
    if #available(iOS 16, *) {
      region = Locale.current.region?.identifier
    } else {
      region = Locale.current.regionCode
    }
    return DeviceLocale(language: Locale.preferredLanguages.first, region: region, timezone: TimeZone.current.identifier)
  }

  /// `initialize` is a foreground unless the app was launched in the
  /// background (a push waking it); later ones come with
  /// `willEnterForegroundNotification`, never `didBecomeActive`, which also
  /// follows the permission prompt and Notification Center. The foreground is
  /// reported right away, so the launch's check-in goes with the first sync;
  /// then the service's notifications found in Notification Center are queued
  /// `displayed`, and a round is asked for to send them.
  func startLifecycle(onForeground: @escaping () -> Void, onBackground: @escaping () -> Void, onEventsQueued: @escaping () -> Void) {
    let foreground = { [weak self] in
      guard let self else { return }
      onForeground()
      Task { @MainActor in
        let queued = await AppNotificationEvents.shared.queueDisplayed(delivered: await self.notificationCenter.deliveredNotificationSnapshots())
        if queued > 0 { onEventsQueued() }
      }
    }
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in foreground() })
    observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in onBackground() })
    if !isInBackground() { foreground() }
  }

  /// Shows an alert explaining that notifications are off, and opens Settings
  /// if the user chooses to. Returns once the alert has been answered, or right
  /// away if it can't be shown. Calls made while it's showing wait for it.
  private func showSettingsPrompt(_ prompt: SettingsPrompt?) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      pendingSettingsPrompts.append(continuation)
      guard pendingSettingsPrompts.count == 1 else { return }
      // `present` does nothing, without calling back, on a view controller
      // that isn't in a window or is going away, which would leave the caller waiting.
      guard let presenter = Self.topViewController(), presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed else {
        NSLog("plingbuddy: no view controller to show the notification settings alert on")
        completeSettingsPrompts()
        return
      }
      let alert = SettingsAlertController(title: prompt?.title ?? Self.defaultTitle, message: prompt?.message ?? Self.defaultMessage, preferredStyle: .alert)
      // The app may take the alert away itself, without a button, when it replaces its windows or views.
      alert.onDisappear = { [weak self] in self?.completeSettingsPrompts() }
      alert.addAction(UIAlertAction(title: prompt?.cancelButton ?? Self.defaultCancelButton, style: .cancel) { _ in self.completeSettingsPrompts() })
      alert.addAction(UIAlertAction(title: prompt?.openButton ?? Self.defaultOpenButton, style: .default) { _ in
        self.openNotificationSettings()
        self.completeSettingsPrompts()
      })
      alert.preferredAction = alert.actions.last
      presenter.present(alert, animated: true)
      if alert.presentingViewController == nil {
        NSLog("plingbuddy: could not present the notification settings alert")
        completeSettingsPrompts()
      }
    }
  }

  func completeSettingsPrompts() {
    let prompts = pendingSettingsPrompts
    pendingSettingsPrompts.removeAll()
    prompts.forEach { $0.resume() }
  }

  private func openNotificationSettings() {
    let urlString: String
    if #available(iOS 16.0, *) {
      urlString = UIApplication.openNotificationSettingsURLString
    } else {
      urlString = UIApplication.openSettingsURLString
    }
    if let url = URL(string: urlString) { UIApplication.shared.open(url) }
  }

  // The Android SDK has the same default texts; keep them in step.
  static let defaultTitle = "Notifications are turned off"
  static let defaultMessage = "To receive notifications, open Settings and allow notifications for this app."
  static let defaultOpenButton = "Open Settings"
  static let defaultCancelButton = "Not now"

  /// The view controller on top of the key window of the foreground scene,
  /// falling back to any scene and window during launch, or nil without a window.
  static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
    guard var top = window?.rootViewController else { return nil }
    while let presented = top.presentedViewController { top = presented }
    return top
  }

  /// Temporary (App Clip) authorization counts as granted; a status a newer
  /// iOS adds as not determined, so it's never reported as a change.
  nonisolated static func permissionStatus(_ status: UNAuthorizationStatus) -> PermissionStatus {
    switch status {
    case .authorized, .ephemeral: return .granted
    case .provisional: return .provisional
    case .denied: return .denied
    case .notDetermined: return .notDetermined
    @unknown default: return .notDetermined
    }
  }

  /// APNs hands over the token as raw bytes; the backend expects lowercase hex.
  nonisolated static func tokenString(from deviceToken: Data) -> String {
    deviceToken.map { String(format: "%02x", $0) }.joined()
  }

  /// Reads the `aps-environment` entitlement from a provisioning profile:
  /// `development` or `production`. App Store and TestFlight builds embed no
  /// profile and use production, which is also the answer for one that can't be read.
  nonisolated static func apnsEnvironment(fromProvisioningProfile profile: Data?) -> String {
    guard let profile else { return "production" }
    // The profile is a signed CMS message with the property list inside as plain text.
    guard
      let start = profile.range(of: Data("<?xml".utf8)) ?? profile.range(of: Data("<plist".utf8)),
      let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
      let propertyList = try? PropertyListSerialization.propertyList(from: profile[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
    else {
      NSLog("plingbuddy: could not read embedded.mobileprovision; assuming the production APNs environment")
      return "production"
    }
    guard let environment = (propertyList["Entitlements"] as? [String: Any])?["aps-environment"] as? String else {
      NSLog("plingbuddy: the provisioning profile has no aps-environment; is the Push Notifications capability on?")
      return "production"
    }
    return environment
  }
}

/// The Settings alert, telling when it's gone however it went, since UIKit runs
/// no button handler when the app dismisses it or replaces its window.
final class SettingsAlertController: UIAlertController {
  var onDisappear: (() -> Void)?

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    onDisappear?()
    onDisappear = nil
  }
}
