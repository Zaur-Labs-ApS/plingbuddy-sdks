import Flutter
import PlingBuddySDK
import UIKit
import UserNotifications

/// The iOS side of the `plingbuddy` plugin, a translation layer over the
/// PlingBuddy iOS SDK's `Bridge` (`spec/bridge.md`):
/// - the method channel `plingbuddy` runs each method as the bridge command of
///   the same name, with JSON text as arguments and result;
/// - the event channel `plingbuddy/events` delivers the bridge's events as
///   `[name, payloadJson]`;
/// - the APNs callbacks, and the notification delegate calls that
///   `FlutterAppDelegate` passes on, go to the SDK's platform hooks.
///
/// Flutter and UIKit call in on the main thread, which the `nonisolated`
/// entry points assume.
@MainActor
public final class PlingBuddyPlugin: NSObject, FlutterPlugin, FlutterStreamHandler, FlutterSceneLifeCycleDelegate {
  /// The instance that answers the notification delegate calls
  /// `FlutterAppDelegate` passes to every registered plugin: the first
  /// registered, so with several engines only one answers.
  static weak var notificationDelegateInstance: PlingBuddyPlugin?

  public nonisolated static func register(with registrar: FlutterPluginRegistrar) {
    MainActor.assumeIsolated {
      let plugin = PlingBuddyPlugin()
      registrar.addMethodCallDelegate(plugin, channel: FlutterMethodChannel(name: "plingbuddy", binaryMessenger: registrar.messenger()))
      FlutterEventChannel(name: "plingbuddy/events", binaryMessenger: registrar.messenger()).setStreamHandler(plugin)
      registrar.addApplicationDelegate(plugin)
      registrar.addSceneDelegate(plugin)
      if notificationDelegateInstance == nil {
        notificationDelegateInstance = plugin
      }
      // At launch rather than at initialize, so a tap that launched the app
      // reaches the SDK. FlutterAppDelegate passes the calls on to plugins by
      // itself, so wrapping it would deliver each twice.
      PlingBuddy.installNotificationDelegate(leavingAlone: { $0 is FlutterAppLifeCycleProvider })
    }
  }

  public nonisolated func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    MainActor.assumeIsolated {
      Bridge.shared.handle(call.method, argumentsJson: call.arguments as? String ?? "{}") { resultJson, code, message in
        if let code {
          result(FlutterError(code: code, message: message, details: nil))
        } else {
          result(resultJson)
        }
      }
    }
  }

  // MARK: - FlutterStreamHandler

  public nonisolated func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    MainActor.assumeIsolated {
      Bridge.shared.setEventListener { name, payloadJson in events([name, payloadJson]) }
    }
    return nil
  }

  public nonisolated func onCancel(withArguments arguments: Any?) -> FlutterError? {
    MainActor.assumeIsolated {
      Bridge.shared.setEventListener(nil)
    }
    return nil
  }

  // MARK: - UIApplicationDelegate

  public nonisolated func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    PlingBuddy.didRegisterForRemoteNotifications(deviceToken: deviceToken)
  }

  public nonisolated func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    PlingBuddy.didFailToRegisterForRemoteNotifications(error: error)
  }

  // MARK: - Notification delegate calls passed on by FlutterAppDelegate

  /// Whether this instance answers a call `FlutterAppDelegate` passed on:
  /// only while it's the center's delegate, so not for calls the SDK's own
  /// delegate forwarded to it, and only on the first registered instance.
  func answersPassedOnCalls(delegate: UNUserNotificationCenterDelegate?) -> Bool {
    delegate is FlutterAppLifeCycleProvider && Self.notificationDelegateInstance === self
  }

  /// Answers for the service's notifications; other plugins answer for theirs.
  public nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    MainActor.assumeIsolated {
      guard answersPassedOnCalls(delegate: center.delegate) else { return }
      _ = PlingBuddy.handleWillPresent(notification, withCompletionHandler: completionHandler)
    }
  }

  /// Answers for taps on the service's notifications; other plugins answer for theirs.
  public nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    MainActor.assumeIsolated {
      guard answersPassedOnCalls(delegate: center.delegate) else { return }
      _ = PlingBuddy.handleDidReceive(response, withCompletionHandler: completionHandler)
    }
  }

  // MARK: - FlutterSceneLifeCycleDelegate

  /// A tap that launched a scene-based app arrives here too, possibly before
  /// any delegate is installed; the SDK reports a response once. Returns
  /// false, so other plugins still get the connection.
  public nonisolated func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    if let response = connectionOptions?.notificationResponse {
      _ = PlingBuddy.handleDidReceive(response, withCompletionHandler: {})
    }
    return false
  }
}
