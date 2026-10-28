import Foundation
import UserNotifications

import PlingBuddyExtension

/// What the SDK reads from a `UNNotification`, as plain values, because tests
/// can't make a `UNNotification`.
struct NotificationSnapshot {
  let userInfo: [AnyHashable: Any]
  /// The notification request's identifier, the same for every delivery path
  /// of one notification.
  let requestIdentifier: String
  /// When iOS delivered it.
  let date: Date

  init(userInfo: [AnyHashable: Any], requestIdentifier: String, date: Date) {
    self.userInfo = userInfo
    self.requestIdentifier = requestIdentifier
    self.date = date
  }

  init(_ notification: UNNotification) {
    self.init(
      userInfo: notification.request.content.userInfo,
      requestIdentifier: notification.request.identifier,
      date: notification.date
    )
  }

  /// The service's id for the notification, or nil if another sender sent it.
  var notificationId: String? {
    PlingBuddyNotificationService.notificationId(from: userInfo)
  }
}

/// Reports the notification events the app itself sees: the service's
/// notifications shown or hidden in the foreground, tapped, and found in
/// Notification Center after being shown while the app wasn't running.
///
/// Process-wide, like the notification delegate. Events are queued and sent
/// once off the main thread, like the extension's; what isn't sent waits for
/// the brain's retrying sender.
@MainActor
final class AppNotificationEvents {
  /// The instance the delegate and the public helpers use. Tests replace it.
  static var shared = AppNotificationEvents()

  private let queue: EventQueue?
  private let readCredentials: () -> EventCredentials?
  private let makeReporter: () -> EventReporter
  private let reportedIds: ReportedNotificationIds
  private let work: DispatchQueue
  private let now: () -> Date

  /// Request identifiers of the responses already reported: a tap that
  /// launched the app can arrive both through the scene and the delegate.
  private var handledResponses: Set<String> = []

  /// Creates the reporter. The defaults are this process's state file and
  /// queue (`StateLocation.current`): the App Group's, or the app's own.
  convenience init() {
    let location = StateLocation.current()
    self.init(
      queue: location.map(EventQueue.at),
      readCredentials: { location.flatMap { EventCredentials.from(StateStore.peek($0.stateFile)) } })
  }

  /// Creates the reporter on `queue`, stamping events with the accepted
  /// installation `readCredentials` reads; tests pass their own.
  init(
    queue: EventQueue?,
    readCredentials: @escaping () -> EventCredentials?,
    sender: EventSender = EventSender(),
    reportedIds: ReportedNotificationIds = .inApplicationSupport(),
    work: DispatchQueue = DispatchQueue(label: "plingbuddy.app_events"),
    now: @escaping () -> Date = Date.init
  ) {
    self.queue = queue
    self.readCredentials = readCredentials
    self.makeReporter = { EventReporter(queue: queue, readCredentials: readCredentials, sender: sender) }
    self.reportedIds = reportedIds
    self.work = work
    self.now = now
  }

  /// Answers `willPresent` for one of the service's notifications with the
  /// app's foreground choice, and reports it `displayed`, or `suppressed`
  /// with reason `foreground` if it's hidden.
  func willPresent(_ notification: NotificationSnapshot) -> UNNotificationPresentationOptions {
    let options = ForegroundPresentation.options
    guard let notificationId = notification.notificationId else { return options }
    if options.isEmpty {
      report([NotificationEvent.make(notificationId: notificationId, type: .suppressed, date: now(), reason: .foreground)])
    } else {
      reportedIds.insert(notificationId)
      report([NotificationEvent.make(notificationId: notificationId, type: .displayed, date: now())])
    }
    return options
  }

  /// Reports a tap on one of the service's notifications as `opened`, after
  /// `displayed` with its delivery date if that wasn't reported yet, in one
  /// request. A dismissal, which iOS only reports for categories that ask for
  /// it, and a response already reported are ignored.
  func didReceive(_ notification: NotificationSnapshot, actionIdentifier: String) {
    guard
      let notificationId = notification.notificationId,
      actionIdentifier != UNNotificationDismissActionIdentifier,
      handledResponses.insert(notification.requestIdentifier).inserted
    else { return }
    var events: [[String: Any]?] = []
    if !reportedIds.contains(notificationId) {
      reportedIds.insert(notificationId)
      events.append(NotificationEvent.make(notificationId: notificationId, type: .displayed, date: notification.date))
    }
    events.append(NotificationEvent.make(notificationId: notificationId, type: .opened, date: now()))
    report(events)
  }

  /// Queues `displayed`, with their delivery dates, for the service's
  /// notifications in `delivered` (Notification Center) that weren't
  /// reported yet, stamped with the accepted installation, without sending
  /// them: the brain sends them with its next round. Returns how many it
  /// queued, once they're in the queue, so a round started after it includes them.
  ///
  /// Afterwards it remembers only the ids still delivered, so the list stays
  /// as small as Notification Center.
  func queueDisplayed(delivered: [NotificationSnapshot]) async -> Int {
    let deliveredIds = delivered.compactMap(\.notificationId)
    let events = delivered.compactMap { notification -> [String: Any]? in
      guard let notificationId = notification.notificationId, !reportedIds.contains(notificationId) else { return nil }
      return NotificationEvent.make(notificationId: notificationId, type: .displayed, date: notification.date)
    }
    reportedIds.replace(with: Set(deliveredIds))
    let queue = queue
    let work = work
    let installationId = readCredentials()?.installationId
    return await withCheckedContinuation { continuation in
      work.async {
        for event in events {
          queue?.add(endpoint: .notifications, installationId: installationId, event: event)
        }
        continuation.resume(returning: events.count)
      }
    }
  }

  /// Waits until everything handed to the background work so far has run.
  /// For tests.
  func waitForWork() {
    work.sync {}
  }

  /// Queues and sends `events`, skipping any that couldn't be built (an id
  /// that isn't a UUID), off the main thread.
  private func report(_ events: [[String: Any]?]) {
    let events = events.compactMap { $0 }
    guard !events.isEmpty else { return }
    let reporter = makeReporter()
    work.async {
      reporter.report(events, to: .notifications)
    }
  }
}

/// The ids of the service's notifications already reported `displayed`, so
/// finding them in Notification Center again doesn't report them again. A JSON
/// array in a file of the app's own (not the App Group's), used on the main
/// actor only, by `AppNotificationEvents`.
final class ReportedNotificationIds {
  private let file: URL?
  private var ids: Set<String>

  /// Reads the ids stored in `file`; nil keeps them in memory only.
  init(file: URL?) {
    self.file = file
    let stored = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    ids = Set(stored ?? [])
  }

  /// The ids in the app's Application Support directory, or in memory only if
  /// it can't be found.
  static func inApplicationSupport() -> ReportedNotificationIds {
    let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    return ReportedNotificationIds(file: directory?.appendingPathComponent("plingbuddy_reported_ids.json"))
  }

  func contains(_ notificationId: String) -> Bool {
    ids.contains(notificationId)
  }

  func insert(_ notificationId: String) {
    guard ids.insert(notificationId).inserted else { return }
    save()
  }

  /// Keeps only `newIds`.
  func replace(with newIds: Set<String>) {
    guard newIds != ids else { return }
    ids = newIds
    save()
  }

  private func save() {
    guard let file, let data = try? JSONEncoder().encode(ids.sorted()) else { return }
    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: file, options: .atomic)
    } catch {
      // Only costs reporting a notification `displayed` twice, which the
      // backend counts once.
      NSLog("plingbuddy: could not save the reported notification ids: \(error)")
    }
  }
}
