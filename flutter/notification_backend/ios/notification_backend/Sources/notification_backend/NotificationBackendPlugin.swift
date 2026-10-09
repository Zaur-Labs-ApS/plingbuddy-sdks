import Flutter
import UIKit
import UserNotifications

// The Swift package builds the extension's sources as a module of their own
// and defines this flag; CocoaPods compiles them into this module.
#if NOTIFICATION_BACKEND_EXTENSION_MODULE
  import notification_backend_extension
#endif

/// The parts of `UNUserNotificationCenter` the plugin uses, so tests can replace it.
@MainActor
protocol NotificationAuthorizing {
  /// Returns whether, and how, the user has authorized notifications.
  func authorizationStatus() async -> UNAuthorizationStatus

  /// Shows the system prompt if the user hasn't answered it yet and returns
  /// whether notifications are authorized.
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

/// The iOS side of the `notification_backend` plugin: asks for notification
/// permission, offering to open Settings once iOS won't prompt any more, and
/// hands Dart the hex-encoded APNs token and the OS version. Dart does all
/// talking to the backend. It also stores the ids Dart shares for the app's
/// Notification Service Extension in the App Group, and lets Dart add events
/// to the `EventQueue` and send what's queued. It shares the notification
/// delegate (see `NotificationCenterDelegate`) and reports the service's
/// notifications shown, hidden and tapped in the app (`AppNotificationEvents`).
///
/// Everything runs on the main actor. Flutter and UIKit call in on the main
/// thread, which the `nonisolated` entry points assume.
@MainActor
public class NotificationBackendPlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private let notificationCenter: NotificationAuthorizing
  private let registerForRemoteNotifications: @MainActor () -> Void
  private let tokenRequestTimeout: TimeInterval
  private let presenter: @MainActor () -> UIViewController?
  private let provisioningProfile: @MainActor () -> Data?
  private let makeSharedStateStore: @MainActor () -> SharedStateStore?
  private let makeEventQueue: @MainActor () -> EventQueue?

  /// Created on the first `shareState`, so app launch doesn't wait for the
  /// App Group container lookup. Nil if the app has no usable App Group.
  private lazy var sharedStateStore: SharedStateStore? = makeSharedStateStore()

  /// Created on the first event queue call, like `sharedStateStore`.
  private lazy var eventQueue: EventQueue? = makeEventQueue()

  /// Runs the event queue's file work off the main thread, one call at a
  /// time, in the order it was asked for: one queue for the whole process,
  /// like Android's executor, so every plugin instance's calls are ordered.
  private static let eventQueueWork = DispatchQueue(label: "notification_backend.events")

  /// Callers waiting for APNs to hand back a device token, keyed so a timeout
  /// only resolves its own request.
  private var pendingTokenRequests: [UUID: CheckedContinuation<String?, Never>] = [:]

  /// Callers waiting for the Settings alert that is showing to be answered.
  private var pendingSettingsPrompts: [CheckedContinuation<Void, Never>] = []

  /// Creates the plugin. The defaults are the real system services; tests
  /// pass fakes.
  ///
  /// - Parameters:
  ///   - notificationCenter: Reads and requests notification authorization.
  ///   - registerForRemoteNotifications: Asks APNs for a token, which arrives
  ///     through the application delegate callbacks below.
  ///   - tokenRequestTimeout: How long to wait for APNs, which neither succeeds
  ///     nor fails while it can't reach Apple's servers (offline device, stuck
  ///     simulator).
  ///   - presenter: Returns the view controller to show the Settings alert on.
  ///   - provisioningProfile: Returns the app's `embedded.mobileprovision`, or
  ///     nil if it has none (App Store builds).
  ///   - sharedStateStore: Returns where the state for the app's Notification
  ///     Service Extension goes, or nil if the app has no App Group for it.
  ///     Called once, on the first `shareState`.
  ///   - eventQueue: Returns the event queue: the App Group's, which the
  ///     extension shares, or else the app's own. Called once, on the first
  ///     event queue call.
  init(
    notificationCenter: NotificationAuthorizing = UNUserNotificationCenter.current(),
    registerForRemoteNotifications: @escaping @MainActor () -> Void = { UIApplication.shared.registerForRemoteNotifications() },
    tokenRequestTimeout: TimeInterval = 15,
    presenter: @escaping @MainActor () -> UIViewController? = { NotificationBackendPlugin.topViewController() },
    provisioningProfile: @escaping @MainActor () -> Data? = {
      Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
    },
    sharedStateStore: @escaping @MainActor () -> SharedStateStore? = { SharedStateStore.forAppGroup() },
    eventQueue: @escaping @MainActor () -> EventQueue? = { EventQueue.forAppGroup() ?? EventQueue.inApplicationSupport() }
  ) {
    self.notificationCenter = notificationCenter
    self.registerForRemoteNotifications = registerForRemoteNotifications
    self.tokenRequestTimeout = tokenRequestTimeout
    self.presenter = presenter
    self.provisioningProfile = provisioningProfile
    self.makeSharedStateStore = sharedStateStore
    self.makeEventQueue = eventQueue
  }

  public nonisolated static func register(with registrar: FlutterPluginRegistrar) {
    MainActor.assumeIsolated {
      register(NotificationBackendPlugin(), with: registrar)
    }
  }

  /// The plugin instance that answers notification delegate calls passed on by
  /// `FlutterAppDelegate`, which passes them to every registered instance: the
  /// first registered, so with several engines only one answers. Tests reset it.
  static weak var notificationDelegateInstance: NotificationBackendPlugin?

  /// Connects `plugin` to the method channel and, so it receives the
  /// `didRegisterForRemoteNotifications` callbacks, to the application
  /// delegate, and installs the SDK's delegate on `notificationCenter`.
  static func register(
    _ plugin: NotificationBackendPlugin,
    with registrar: FlutterPluginRegistrar,
    notificationCenter: NotificationDelegateHolding = UNUserNotificationCenter.current()
  ) {
    let channel = FlutterMethodChannel(name: "notification_backend", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: channel)
    registrar.addApplicationDelegate(plugin)
    registrar.addSceneDelegate(plugin)
    if notificationDelegateInstance == nil {
      notificationDelegateInstance = plugin
    }
    NotificationCenterDelegate.installIfNeeded(on: notificationCenter)
  }

  public nonisolated func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    MainActor.assumeIsolated {
      switch call.method {
      case "askForPermission":
        let settingsPrompt = SettingsPrompt(arguments: call.arguments)
        Task {
          result(await self.askForPermission(settingsPrompt: settingsPrompt))
        }
      case "getToken":
        Task {
          result(await self.getToken())
        }
      case "getOperatingSystemVersion":
        result(UIDevice.current.systemVersion)
      case "getLocaleAndTimezone":
        result(Self.localeAndTimezone())
      case "getPermissionStatus":
        Task {
          result(Self.permissionStatus(await self.notificationCenter.authorizationStatus()))
        }
      case "getApnsEnvironment":
        result(self.apnsEnvironment())
      case "reportDeliveredNotifications":
        let args = call.arguments as? [String: Any] ?? [:]
        let subscriptionId = args["subscriptionId"] as? String
        Task {
          let delivered = await self.notificationCenter.deliveredNotificationSnapshots()
          result(await AppNotificationEvents.shared.queueDisplayed(delivered: delivered, subscriptionId: subscriptionId))
        }
      case "setShowInForeground":
        let args = call.arguments as? [String: Any] ?? [:]
        ForegroundPresentation.showInForeground = args["show"] as? Bool
        result(nil)
      case "shareState":
        if self.shareState(arguments: call.arguments) {
          result(nil)
        } else {
          result(FlutterError(code: "invalid_arguments", message: "shareState needs an applicationId and a baseUrl", details: nil))
        }
      case "queueEvent":
        self.queueEvent(arguments: call.arguments, result: result)
      case "pendingEvents":
        self.onEventQueue(result) { queue in
          queue.pending().map { queued -> [String: Any] in
            [
              "name": queued.name,
              "endpoint": queued.endpoint.rawValue,
              "subscriptionId": queued.subscriptionId ?? NSNull(),
              "event": queued.event,
            ]
          }
        }
      case "removeEvents":
        let args = call.arguments as? [String: Any] ?? [:]
        let names = args["names"] as? [String] ?? []
        self.onEventQueue(result) { queue in
          queue.remove(names)
          return nil
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Prompts for permission if the user hasn't been asked yet, or was only
  /// given provisional (quiet) delivery. If they previously denied it, shows
  /// an alert offering to open the app's notification settings. Returns the
  /// APNs token when authorized, otherwise nil.
  func askForPermission(settingsPrompt: SettingsPrompt) async -> String? {
    switch await notificationCenter.authorizationStatus() {
    case .notDetermined, .provisional:
      let granted: Bool
      do {
        granted = try await notificationCenter.requestAuthorization(options: [.alert, .sound, .badge])
      } catch {
        NSLog("notification_backend: requesting notification authorization failed: \(error)")
        granted = false
      }
      return granted ? await registerForToken() : nil
    case .denied:
      // iOS won't show the system prompt again, so offer to send the user to Settings.
      // The resume check picks up the token once they come back.
      await showSettingsPrompt(settingsPrompt)
      return nil
    case .authorized, .ephemeral:
      return await registerForToken()
    @unknown default:
      return nil
    }
  }

  /// Returns the APNs token if notifications are authorized, provisionally
  /// included, without ever prompting.
  func getToken() async -> String? {
    switch await notificationCenter.authorizationStatus() {
    case .authorized, .provisional, .ephemeral:
      return await registerForToken()
    default:
      return nil
    }
  }

  /// Asks APNs for the token and waits up to `tokenRequestTimeout`. Requests
  /// made while one is waiting share its registration and its answer.
  private func registerForToken() async -> String? {
    let requestId = UUID()
    return await withCheckedContinuation { continuation in
      let registrationInFlight = !pendingTokenRequests.isEmpty
      pendingTokenRequests[requestId] = continuation

      DispatchQueue.main.asyncAfter(deadline: .now() + tokenRequestTimeout) {
        guard let pending = self.pendingTokenRequests.removeValue(forKey: requestId) else { return }
        NSLog("notification_backend: timed out waiting for an APNs token")
        pending.resume(returning: nil)
      }

      if !registrationInFlight {
        registerForRemoteNotifications()
      }
    }
  }

  private func completeTokenRequests(with token: String?) {
    let requests = pendingTokenRequests
    pendingTokenRequests.removeAll()
    requests.values.forEach { $0.resume(returning: token) }
  }

  /// Shows an alert explaining that notifications are off, and opens Settings
  /// if the user chooses to. Returns once the alert has been answered, or right
  /// away if it can't be shown. Calls made while it's showing wait for it.
  private func showSettingsPrompt(_ prompt: SettingsPrompt) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      pendingSettingsPrompts.append(continuation)
      if pendingSettingsPrompts.count > 1 { return }

      // `present` does nothing, without calling back, on a view controller that
      // isn't in a window or is going away, which would leave Dart waiting.
      guard let presenter = presenter(), presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed else {
        NSLog("notification_backend: no view controller to show the notification settings alert on")
        completeSettingsPrompts()
        return
      }

      let alert = UIAlertController(title: prompt.title, message: prompt.message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: prompt.cancelButton, style: .cancel) { _ in
        self.completeSettingsPrompts()
      })
      alert.addAction(UIAlertAction(title: prompt.openSettingsButton, style: .default) { _ in
        self.openNotificationSettings()
        self.completeSettingsPrompts()
      })
      alert.preferredAction = alert.actions.last
      presenter.present(alert, animated: true)

      if alert.presentingViewController == nil {
        NSLog("notification_backend: could not present the notification settings alert")
        completeSettingsPrompts()
      }
    }
  }

  /// Resumes everyone waiting for the Settings alert.
  func completeSettingsPrompts() {
    let prompts = pendingSettingsPrompts
    pendingSettingsPrompts.removeAll()
    prompts.forEach { $0.resume() }
  }

  /// Returns the view controller on top of the key window of the foreground
  /// scene, falling back to any scene and window during launch or activation,
  /// or nil if the app has no window yet.
  static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first

    guard var top = window?.rootViewController else {
      NSLog("notification_backend: found no window to show the notification settings alert in")
      return nil
    }
    while let presented = top.presentedViewController {
      top = presented
    }
    return top
  }

  private func openNotificationSettings() {
    let urlString: String
    if #available(iOS 16.0, *) {
      urlString = UIApplication.openNotificationSettingsURLString
    } else {
      urlString = UIApplication.openSettingsURLString
    }
    if let url = URL(string: urlString) {
      UIApplication.shared.open(url)
    }
  }

  /// Returns the user's first preferred language as a BCP 47 tag (e.g.
  /// `da-DK`), the region set in Settings (`DK`) and the IANA time zone name
  /// (`Europe/Copenhagen`), leaving out what's missing. Dart filters them;
  /// the backend reduces the language tag to its language.
  ///
  /// The language comes from `preferredLanguages`, not `Locale.current`,
  /// which falls back to the app's development language when the app isn't
  /// translated into the user's.
  nonisolated static func localeAndTimezone(
    preferredLanguages: [String] = Locale.preferredLanguages,
    locale: Locale = .current,
    timeZone: TimeZone = .current
  ) -> [String: String] {
    var values = ["timezone": timeZone.identifier]
    if let language = preferredLanguages.first {
      values["language"] = language
    }
    if let country = region(of: locale) {
      values["country"] = country
    }
    return values
  }

  private nonisolated static func region(of locale: Locale) -> String? {
    if #available(iOS 16, *) {
      return locale.region?.identifier
    }
    return locale.regionCode
  }

  /// Returns the APNs environment this build's tokens belong to,
  /// `development` or `production`, so the backend can send to the right one.
  /// Simulator builds always use the development environment.
  func apnsEnvironment() -> String {
    #if targetEnvironment(simulator)
      return "development"
    #else
      return Self.apnsEnvironment(fromProvisioningProfile: provisioningProfile())
    #endif
  }

  /// Reads the `aps-environment` entitlement from a provisioning profile.
  ///
  /// Development and ad hoc builds embed their profile; App Store and
  /// TestFlight builds don't, and always use production, which is also the
  /// answer when the profile can't be read.
  nonisolated static func apnsEnvironment(fromProvisioningProfile profile: Data?) -> String {
    guard let profile else { return "production" }

    // The profile is a signed CMS message with the property list inside as plain text.
    guard
      let start = profile.range(of: Data("<?xml".utf8)) ?? profile.range(of: Data("<plist".utf8)),
      let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
      let propertyList = try? PropertyListSerialization.propertyList(
        from: profile[start.lowerBound..<end.upperBound], format: nil
      ) as? [String: Any]
    else {
      NSLog("notification_backend: could not read embedded.mobileprovision; assuming the production APNs environment")
      return "production"
    }

    let entitlements = propertyList["Entitlements"] as? [String: Any]
    guard let environment = entitlements?["aps-environment"] as? String else {
      NSLog("notification_backend: the provisioning profile has no aps-environment; is the Push Notifications capability on?")
      return "production"
    }
    return environment
  }

  /// Stores the application, base URL and subscription sent from Dart for the
  /// app's Notification Service Extension, or removes them when there's no
  /// subscription. Does nothing if the app has no App Group.
  ///
  /// Returns false, changing nothing, if the application id or base URL is
  /// missing. Dart then gets an error, so it doesn't count the state as
  /// shared and sends it again after its next write.
  func shareState(arguments: Any?) -> Bool {
    let args = arguments as? [String: Any] ?? [:]
    guard let applicationId = args["applicationId"] as? String, let baseUrl = args["baseUrl"] as? String else {
      return false
    }
    guard let sharedStateStore else { return true }
    let state = (args["subscriptionId"] as? String).map {
      SharedState(applicationId: applicationId, baseUrl: baseUrl, subscriptionId: $0)
    }
    sharedStateStore.write(state)
    return true
  }

  /// Adds the event Dart sends to the queue and answers its name. Answers an
  /// error if the endpoint or event is missing or the event couldn't be saved.
  func queueEvent(arguments: Any?, result: @escaping FlutterResult) {
    let args = arguments as? [String: Any] ?? [:]
    guard
      let endpoint = (args["endpoint"] as? String).flatMap(EventEndpoint.init(rawValue:)),
      let event = args["event"] as? [String: Any]
    else {
      result(FlutterError(code: "invalid_arguments", message: "queueEvent needs a known endpoint and an event", details: nil))
      return
    }
    let subscriptionId = args["subscriptionId"] as? String
    onEventQueue(result) { queue in
      queue.add(endpoint: endpoint, subscriptionId: subscriptionId, event: event)
        ?? FlutterError(code: "failed", message: "Could not queue the event", details: nil)
    }
  }

  /// Runs `work` on the event queue off the main thread and answers its
  /// result on the main thread, where Flutter expects answers.
  private func onEventQueue(_ result: @escaping FlutterResult, _ work: @escaping @Sendable (EventQueue) -> Any?) {
    guard let queue = eventQueue else {
      result(FlutterError(code: "unavailable", message: "The event queue's directory can't be opened", details: nil))
      return
    }
    Self.eventQueueWork.async {
      let answer = work(queue)
      DispatchQueue.main.async { result(answer) }
    }
  }

  /// `status` by the names of Dart's `NotificationPermission`. Temporary
  /// (App Clip) authorization counts as granted; a status a newer iOS adds as
  /// not decided, so it's never reported as a change.
  nonisolated static func permissionStatus(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized, .ephemeral: return "granted"
    case .provisional: return "provisional"
    case .denied: return "denied"
    case .notDetermined: return "notDetermined"
    @unknown default: return "notDetermined"
    }
  }

  /// APNs hands over the token as raw bytes; backends expect it hex-encoded.
  nonisolated static func tokenString(from deviceToken: Data) -> String {
    deviceToken.map { String(format: "%02x", $0) }.joined()
  }

  // MARK: - Notification delegate

  /// For an app that sets its own `UNUserNotificationCenter` delegate after
  /// the plugin registered, which replaces the plugin's. Call it first in that
  /// delegate's `willPresent`: for the notification service's notifications
  /// it calls `completionHandler` with the app's foreground choice from
  /// `init()` and returns true. For any other it returns false without calling
  /// it, and the app answers.
  public nonisolated static func handleWillPresent(
    _ notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) -> Bool {
    handleWillPresent(NotificationSnapshot(notification), withCompletionHandler: completionHandler)
  }

  /// `handleWillPresent(_:withCompletionHandler:)` on a snapshot, which tests
  /// can make.
  nonisolated static func handleWillPresent(
    _ notification: NotificationSnapshot,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) -> Bool {
    guard notification.notificationId != nil else { return false }
    onMainActor { completionHandler(AppNotificationEvents.shared.willPresent(notification)) }
    return true
  }

  /// For an app that sets its own `UNUserNotificationCenter` delegate, like
  /// `handleWillPresent(_:withCompletionHandler:)`. Call it first in that
  /// delegate's `didReceive`: for a response to the notification service's
  /// notifications it calls `completionHandler` and returns true. For any
  /// other it returns false without calling it, and the app handles it.
  public nonisolated static func handleDidReceive(
    _ response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) -> Bool {
    handleDidReceive(
      NotificationSnapshot(response.notification),
      actionIdentifier: response.actionIdentifier,
      withCompletionHandler: completionHandler
    )
  }

  /// `handleDidReceive(_:withCompletionHandler:)` on a snapshot, which tests
  /// can make.
  nonisolated static func handleDidReceive(
    _ notification: NotificationSnapshot,
    actionIdentifier: String,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) -> Bool {
    guard notification.notificationId != nil else { return false }
    onMainActor {
      AppNotificationEvents.shared.didReceive(notification, actionIdentifier: actionIdentifier)
      completionHandler()
    }
    return true
  }

  /// Whether this instance answers the notification delegate calls
  /// `FlutterAppDelegate` passes on: only while it's `center`'s delegate (so
  /// not when they came through the SDK's own delegate, which forwarded them
  /// to it) and only the first registered instance.
  func answersPassedOnNotificationCalls(delegate: UNUserNotificationCenterDelegate?) -> Bool {
    delegate is FlutterAppLifeCycleProvider && Self.notificationDelegateInstance === self
  }

  /// Called by `FlutterAppDelegate` when the app made it the notification
  /// center's delegate. Answers only for the service's notifications; other
  /// plugins answer for theirs.
  public nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    MainActor.assumeIsolated {
      guard answersPassedOnNotificationCalls(delegate: center.delegate) else { return }
      _ = Self.handleWillPresent(notification, withCompletionHandler: completionHandler)
    }
  }

  /// Called by `FlutterAppDelegate` when the app made it the notification
  /// center's delegate, like `userNotificationCenter(_:willPresent:withCompletionHandler:)`.
  public nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    MainActor.assumeIsolated {
      guard answersPassedOnNotificationCalls(delegate: center.delegate) else { return }
      _ = Self.handleDidReceive(response, withCompletionHandler: completionHandler)
    }
  }

  // MARK: - FlutterSceneLifeCycleDelegate

  /// A tap on a notification that launched an app using scenes arrives here
  /// as well, and may arrive before the plugin's notification delegate is
  /// installed, so it's reported here too; `AppNotificationEvents` reports a
  /// response once. Returns false, so other plugins still get the connection.
  public nonisolated func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    MainActor.assumeIsolated {
      if let response = connectionOptions?.notificationResponse {
        AppNotificationEvents.shared.didReceive(
          NotificationSnapshot(response.notification),
          actionIdentifier: response.actionIdentifier
        )
      }
    }
    return false
  }

  // MARK: - UIApplicationDelegate

  public nonisolated func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    MainActor.assumeIsolated {
      completeTokenRequests(with: Self.tokenString(from: deviceToken))
    }
  }

  public nonisolated func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NSLog("notification_backend: failed to register for remote notifications: \(error)")
    MainActor.assumeIsolated {
      completeTokenRequests(with: nil)
    }
  }
}

/// Text for the alert shown when notifications were previously denied.
struct SettingsPrompt {
  let title: String
  let message: String
  let openSettingsButton: String
  let cancelButton: String

  /// Reads the texts sent from Dart, falling back to the defaults for any left out.
  init(arguments: Any?) {
    let args = arguments as? [String: Any] ?? [:]
    title = args["settingsTitle"] as? String ?? "Notifications are turned off"
    message = args["settingsMessage"] as? String
      ?? "To receive notifications, open Settings and allow notifications for this app."
    openSettingsButton = args["settingsOpenButton"] as? String ?? "Open Settings"
    cancelButton = args["settingsCancelButton"] as? String ?? "Not now"
  }
}
