import Flutter
import UIKit
import UserNotifications

public class NotificationBackendPlugin: NSObject, FlutterPlugin {
  /// Callers waiting for APNs to hand back a device token, keyed so a timeout
  /// only resolves its own request.
  private var pendingTokenRequests: [UUID: CheckedContinuation<String?, Never>] = [:]

  /// APNs neither succeeds nor fails while it can't reach Apple's servers
  /// (offline device, stuck simulator), so give up after this long.
  private static let tokenRequestTimeout: TimeInterval = 15

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "notification_backend", binaryMessenger: registrar.messenger())
    let instance = NotificationBackendPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    // Needed to receive the didRegisterForRemoteNotifications callbacks below.
    registrar.addApplicationDelegate(instance)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "askForPermission":
      let settingsPrompt = SettingsPrompt(arguments: call.arguments)
      Task { @MainActor in
        result(await self.askForPermission(settingsPrompt: settingsPrompt))
      }
    case "getToken":
      Task { @MainActor in
        result(await self.getToken())
      }
    case "getOperatingSystemVersion":
      result(UIDevice.current.systemVersion)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Prompts for permission if the user hasn't been asked yet. If they previously
  /// denied it, shows an alert offering to open the app's notification settings.
  /// Returns the APNs token when authorized, otherwise nil.
  @MainActor
  private func askForPermission(settingsPrompt: SettingsPrompt) async -> String? {
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()

    switch settings.authorizationStatus {
    case .notDetermined:
      let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
      return granted ? await registerForToken() : nil
    case .denied:
      // iOS won't show the system prompt again, so offer to send the user to Settings.
      // The resume check picks up the token once they come back.
      await showSettingsPrompt(settingsPrompt)
      return nil
    case .authorized, .provisional, .ephemeral:
      return await registerForToken()
    @unknown default:
      return nil
    }
  }

  /// Returns the APNs token if notifications are authorized, without ever prompting.
  @MainActor
  private func getToken() async -> String? {
    let settings = await UNUserNotificationCenter.current().notificationSettings()

    switch settings.authorizationStatus {
    case .authorized, .provisional, .ephemeral:
      return await registerForToken()
    default:
      return nil
    }
  }

  @MainActor
  private func registerForToken() async -> String? {
    let requestId = UUID()
    return await withCheckedContinuation { continuation in
      pendingTokenRequests[requestId] = continuation
      UIApplication.shared.registerForRemoteNotifications()

      DispatchQueue.main.asyncAfter(deadline: .now() + Self.tokenRequestTimeout) {
        guard let pending = self.pendingTokenRequests.removeValue(forKey: requestId) else { return }
        NSLog("notification_backend: timed out waiting for an APNs token")
        pending.resume(returning: nil)
      }
    }
  }

  /// Shows an alert explaining that notifications are off, and opens Settings
  /// if the user chooses to. Returns once the alert has been dismissed.
  @MainActor
  private func showSettingsPrompt(_ prompt: SettingsPrompt) async {
    guard let presenter = topViewController() else { return }

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let alert = UIAlertController(title: prompt.title, message: prompt.message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: prompt.cancelButton, style: .cancel) { _ in
        continuation.resume()
      })
      alert.addAction(UIAlertAction(title: prompt.openSettingsButton, style: .default) { _ in
        self.openNotificationSettings()
        continuation.resume()
      })
      alert.preferredAction = alert.actions.last
      presenter.present(alert, animated: true)
    }
  }

  @MainActor
  private func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }

    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  @MainActor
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

  /// APNs hands over the token as raw bytes; backends expect it hex-encoded.
  static func tokenString(from deviceToken: Data) -> String {
    deviceToken.map { String(format: "%02x", $0) }.joined()
  }

  private func completeTokenRequests(with token: String?) {
    let requests = pendingTokenRequests
    pendingTokenRequests.removeAll()
    requests.values.forEach { $0.resume(returning: token) }
  }

  // MARK: - UIApplicationDelegate

  public func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    completeTokenRequests(with: Self.tokenString(from: deviceToken))
  }

  public func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NSLog("notification_backend: failed to register for remote notifications: \(error)")
    completeTokenRequests(with: nil)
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
