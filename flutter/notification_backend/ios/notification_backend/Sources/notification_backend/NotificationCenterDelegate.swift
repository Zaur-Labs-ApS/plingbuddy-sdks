import Flutter
import UserNotifications

#if NOTIFICATION_BACKEND_EXTENSION_MODULE
  import notification_backend_extension
#endif

/// The part of `UNUserNotificationCenter` that holds its delegate, so tests can
/// replace it.
protocol NotificationDelegateHolding: AnyObject {
  var delegate: UNUserNotificationCenterDelegate? { get set }
}

extension UNUserNotificationCenter: NotificationDelegateHolding {}

/// How the service's notifications are presented while the app is in the
/// foreground. Process-wide, because it's the app's choice, whichever engine
/// Dart's `init()` ran in.
@MainActor
enum ForegroundPresentation {
  /// Whether the app chose to show the service's notifications in the
  /// foreground. Nil means it didn't choose, and they're hidden, which is
  /// what iOS does for an app without a notification delegate.
  static var showInForeground: Bool?

  /// The options `willPresent` answers for one of the service's notifications.
  static var options: UNNotificationPresentationOptions {
    showInForeground == true ? [.banner, .list, .sound, .badge] : []
  }

  /// Whether `userInfo` is a push from the notification service, which the
  /// SDK answers for; any other is left to the app.
  nonisolated static func isServiceNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
    NotificationBackendExtension.notificationId(from: userInfo) != nil
  }
}

/// The `UNUserNotificationCenter` delegate the plugin installs when it
/// registers. iOS has one delegate slot, so it keeps the delegate that was
/// there before and forwards to it every call that isn't about the service's
/// notifications, and every tap.
///
/// It isn't installed over `FlutterAppDelegate` (any `FlutterAppLifeCycleProvider`),
/// which passes these calls to every plugin already: the plugin then answers
/// from its own delegate methods.
final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate {
  /// The delegate that was set before; held weakly, like the notification
  /// center holds its own.
  private(set) weak var previous: UNUserNotificationCenterDelegate?

  /// The installed delegate, kept here because the notification center holds
  /// its delegate weakly. Set once per process, so several engines don't wrap
  /// one another. Tests reset it.
  @MainActor static var installed: NotificationCenterDelegate?

  init(previous: UNUserNotificationCenterDelegate?) {
    self.previous = previous
  }

  /// Makes a new `NotificationCenterDelegate` `center`'s delegate, wrapping
  /// the current one, unless one was installed already in this process or the
  /// current one is a `FlutterAppLifeCycleProvider`. Returns whether it did.
  @MainActor
  @discardableResult
  static func installIfNeeded(on center: NotificationDelegateHolding) -> Bool {
    guard installed == nil else { return false }
    // Wrapping it would hand each call to the plugin twice, and with a plugin
    // that forwards to the delegate it replaced, in a loop.
    if center.delegate is FlutterAppLifeCycleProvider { return false }
    let delegate = NotificationCenterDelegate(previous: center.delegate)
    installed = delegate
    center.delegate = delegate
    return true
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let previous = previous
    willPresent(
      userInfo: notification.request.content.userInfo,
      forward: { handler in
        previous?.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: handler) != nil
      },
      completionHandler: completionHandler
    )
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let previous = previous
    didReceive(
      forward: { handler in
        previous?.userNotificationCenter?(center, didReceive: response, withCompletionHandler: handler) != nil
      },
      completionHandler: completionHandler
    )
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
    previous?.userNotificationCenter?(center, openSettingsFor: notification)
  }

  /// Answers `willPresent` for a notification with `userInfo`: the service's
  /// get the app's foreground choice, any other goes to `forward`, which
  /// returns false if the previous delegate didn't take it. iOS's default for
  /// those is to hide them. `completionHandler` is called exactly once.
  func willPresent(
    userInfo: [AnyHashable: Any],
    forward: @escaping (@escaping (UNNotificationPresentationOptions) -> Void) -> Bool,
    completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let isServiceNotification = ForegroundPresentation.isServiceNotification(userInfo)
    onMainActor {
      if isServiceNotification {
        completionHandler(ForegroundPresentation.options)
      } else if !forward(completionHandler) {
        completionHandler([])
      }
    }
  }

  /// Answers `didReceive`: every response goes to `forward`, so the app still
  /// sees taps on the service's notifications, and if the previous delegate
  /// didn't take it, `completionHandler` is called here. Exactly once either way.
  func didReceive(forward: @escaping (@escaping () -> Void) -> Bool, completionHandler: @escaping () -> Void) {
    onMainActor {
      if !forward(completionHandler) {
        completionHandler()
      }
    }
  }
}

/// Runs `work` on the main actor: right away on the main thread, where iOS
/// calls the notification delegate, otherwise as soon as the main thread is free.
func onMainActor(_ work: @escaping @MainActor () -> Void) {
  if Thread.isMainThread {
    MainActor.assumeIsolated(work)
  } else {
    DispatchQueue.main.async { MainActor.assumeIsolated(work) }
  }
}
