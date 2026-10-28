import PlingBuddyExtension
import UserNotifications

/// The part of `UNUserNotificationCenter` that holds its delegate, so tests can
/// replace it.
protocol NotificationDelegateHolding: AnyObject {
  var delegate: UNUserNotificationCenterDelegate? { get set }
}

extension UNUserNotificationCenter: NotificationDelegateHolding {}

/// How the service's notifications are presented while the app is in the
/// foreground: the choice of the last valid `initialize`, read from the state
/// file, as Android's messaging service reads it. So it holds before
/// `initialize` in this process too, which matters because a framework
/// installs the delegate at launch, and an ignored `initialize` changes nothing.
@MainActor
enum ForegroundPresentation {
  /// Where the state file is; tests point it elsewhere.
  static var stateFile: () -> URL? = { StateLocation.current()?.stateFile }

  /// Whether the app chose to show the service's notifications in the
  /// foreground. Nil means it didn't choose, or the file can't be read yet
  /// (before the first unlock), and they're hidden, which is what iOS does
  /// for an app without a notification delegate.
  static var showInForeground: Bool? { stateFile().flatMap(StateFile.read)?.showNotificationsInForeground }

  /// The options `willPresent` answers for one of the service's notifications.
  static var options: UNNotificationPresentationOptions {
    showInForeground == true ? [.banner, .list, .sound, .badge] : []
  }
}

/// The `UNUserNotificationCenter` delegate the SDK installs at `initialize`, or
/// at launch when a framework wrapper calls `PlingBuddy.installNotificationDelegate`.
/// iOS has one delegate slot, so it keeps the delegate that was there before
/// and forwards to it every call that isn't about the service's notifications,
/// and every tap. It reports the service's notifications through
/// `AppNotificationEvents`.
///
/// A framework wrapper whose own delegate already passes these calls on (such
/// as Flutter's) tells `installIfNeeded` to leave it alone, and answers
/// through `PlingBuddy.handleWillPresent` and `handleDidReceive` instead.
final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate {
  /// The delegate that was set before; held weakly, like the notification
  /// center holds its own.
  private(set) weak var previous: UNUserNotificationCenterDelegate?

  /// The installed delegate, kept here because the notification center holds
  /// its delegate weakly. Set once per process, so it never wraps itself.
  /// Tests reset it.
  @MainActor static var installed: NotificationCenterDelegate?

  init(previous: UNUserNotificationCenterDelegate?) {
    self.previous = previous
  }

  /// Whether a delegate already in the slot must not be wrapped; a framework
  /// wrapper sets it for a delegate that passes the calls on by itself, where
  /// wrapping would deliver each call twice, and could loop.
  @MainActor static var leavesAlone: (UNUserNotificationCenterDelegate) -> Bool = { _ in false }

  /// Makes a new `NotificationCenterDelegate` `center`'s delegate, wrapping
  /// the current one, unless one was installed already in this process or
  /// `leavesAlone` says not to. Returns whether it did.
  @MainActor
  @discardableResult
  static func installIfNeeded(on center: NotificationDelegateHolding) -> Bool {
    guard installed == nil else { return false }
    if let current = center.delegate, leavesAlone(current) { return false }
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
      NotificationSnapshot(notification),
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
      NotificationSnapshot(response.notification),
      actionIdentifier: response.actionIdentifier,
      forward: { handler in
        previous?.userNotificationCenter?(center, didReceive: response, withCompletionHandler: handler) != nil
      },
      completionHandler: completionHandler
    )
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
    previous?.userNotificationCenter?(center, openSettingsFor: notification)
  }

  /// Answers `willPresent` for `notification`: the service's get the app's
  /// foreground choice and are reported, any other goes to `forward`, which
  /// returns false if the previous delegate didn't take it. iOS's default for
  /// those is to hide them. `completionHandler` is called exactly once.
  func willPresent(
    _ notification: NotificationSnapshot,
    forward: @escaping (@escaping (UNNotificationPresentationOptions) -> Void) -> Bool,
    completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    onMainActor {
      if notification.notificationId != nil {
        completionHandler(AppNotificationEvents.shared.willPresent(notification))
      } else if !forward(completionHandler) {
        completionHandler([])
      }
    }
  }

  /// Answers `didReceive`: a tap on the service's notifications is reported,
  /// then every response goes to `forward`, so the app still sees it, and if
  /// the previous delegate didn't take it, `completionHandler` is called here.
  /// Exactly once either way.
  func didReceive(
    _ notification: NotificationSnapshot,
    actionIdentifier: String,
    forward: @escaping (@escaping () -> Void) -> Bool,
    completionHandler: @escaping () -> Void
  ) {
    onMainActor {
      AppNotificationEvents.shared.didReceive(notification, actionIdentifier: actionIdentifier)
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
