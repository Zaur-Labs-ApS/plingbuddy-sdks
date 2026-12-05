import Foundation
import PlingBuddyExtension

/// Queues the device events: `app_launched`, `app_resumed`, permission changes and
/// `token_refreshed`. They go into the same queue as the native notification
/// events, stamped with the installation if the backend accepted it.
final class DeviceEvents {
  private let store: StateStore
  private let queue: EventQueue
  private let clock: Clock
  /// `initialize` reports its foreground on the caller's thread, and later ones arrive on the main queue.
  private let launchLock = NSLock()
  private var launched = false

  init(store: StateStore, queue: EventQueue, clock: Clock) {
    self.store = store
    self.queue = queue
    self.clock = clock
  }

  /// The app came to the foreground: `app_launched` the first time in this
  /// process, `app_resumed` after that.
  func appForeground() {
    launchLock.lock()
    let wasLaunched = launched
    launched = true
    launchLock.unlock()
    queueEvent(wasLaunched ? "app_resumed" : "app_launched")
  }

  func tokenRefreshed() { queueEvent("token_refreshed") }

  /// Compares `status` with the last one stored. A difference is queued and
  /// then stored, so a change that couldn't be queued is tried again;
  /// `notDetermined` is stored but never reported. The first reading counts as a change.
  func recordPermission(_ status: PermissionStatus) {
    guard let last = store.read({ [$0.lastPermission] })?.first else { return }
    guard last != status.rawValue else { return }
    if status != .notDetermined {
      let type: String
      switch status {
      case .granted: type = "permission_granted"
      case .provisional: type = "permission_provisional"
      default: type = "permission_denied"
      }
      guard queueEvent(type) else { return }
    }
    store.update { $0.lastPermission = status.rawValue }
  }

  @discardableResult
  private func queueEvent(_ type: String) -> Bool {
    let stamp = store.read { $0.isAccepted ? $0.installationId : nil } ?? nil
    let event: [String: Any] = ["event_type": type, "occurred_at": EventReporter.occurredAt(clock.now)]
    return queue.add(endpoint: .devices, installationId: stamp, event: event) != nil
  }
}
