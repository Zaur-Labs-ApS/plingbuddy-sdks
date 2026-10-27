import Foundation

/// What became of a batch of events sent to the backend.
public enum SendOutcome {
  /// Stored (200, 201 or 204): drop the batch.
  case sent
  /// Refused with a 400, which sending it again would get too: drop the batch.
  case rejected
  /// Not stored, e.g. offline, a timeout or a 5xx: keep the batch for later.
  case kept
}

/// Sends a batch of events to the backend once, without retrying: only Dart
/// retries, from what's left in the `EventQueue`.
public final class EventSender {
  private let session: URLSession

  /// Creates a sender on `session`; tests pass one with a stubbed network.
  init(session: URLSession) {
    self.session = session
  }

  /// One session for every sender in the process, which gives up after 10
  /// seconds, well within the time iOS gives a Notification Service
  /// Extension. Shared, so reporting many events doesn't pile up sessions.
  private static let sharedSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 10
    configuration.timeoutIntervalForResource = 10
    return URLSession(configuration: configuration)
  }()

  /// Creates a sender on the process's shared session.
  public convenience init() {
    self.init(session: Self.sharedSession)
  }

  /// Sends `events` for `endpoint` under the application and subscription in
  /// `state`, and calls `completion` with the outcome, on a background queue.
  public func send(
    _ events: [[String: Any]],
    to endpoint: EventEndpoint,
    for state: SharedState,
    completion: @escaping (SendOutcome) -> Void
  ) {
    let body: [String: Any] = [
      "application_id": state.applicationId,
      "subscription_id": state.subscriptionId,
      "events": events,
    ]
    guard
      let url = URL(string: "sdk/v1/events/\(endpoint.rawValue)/", relativeTo: URL(string: state.baseUrl)),
      JSONSerialization.isValidJSONObject(body),
      let data = try? JSONSerialization.data(withJSONObject: body)
    else {
      completion(.kept)
      return
    }
    var request = URLRequest(url: url.absoluteURL)
    request.httpMethod = "POST"
    request.httpBody = data
    request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    session.dataTask(with: request) { _, response, error in
      guard error == nil, let status = (response as? HTTPURLResponse)?.statusCode else {
        completion(.kept)
        return
      }
      // The same successes Dart accepts, so both senders treat an answer alike.
      switch status {
      case 200, 201, 204: completion(.sent)
      case 400: completion(.rejected)
      default: completion(.kept)
      }
    }.resume()
  }
}

/// Reports events the native side sees, such as a push being received in the
/// Notification Service Extension: the entry point for the hooks.
///
/// Each event is queued first, so it survives the process being killed, then
/// sent once right away. It's removed from the queue if the backend stored or
/// refused it; otherwise it waits for Dart, which sends what's left on the
/// next launch or resume.
public final class EventReporter {
  private let queue: EventQueue?
  private let sharedStateStore: SharedStateStore?
  private let sender: EventSender

  /// Creates a reporter that queues events in `queue`, stamps them with the
  /// subscription in `sharedStateStore`, and sends them with `sender`.
  ///
  /// Either store is nil when the process can't open the App Group: without a
  /// queue events are sent once but not queued, and without shared state they
  /// are only queued, unstamped, for Dart to send. Public because the plugin, a
  /// separate module under Swift Package Manager, creates its reporter with
  /// its own queue.
  public init(queue: EventQueue?, sharedStateStore: SharedStateStore?, sender: EventSender = EventSender()) {
    self.queue = queue
    self.sharedStateStore = sharedStateStore
    self.sender = sender
  }

  /// Creates a reporter on the queue and shared state in the App Group named
  /// in `bundle`'s Info.plist. Without a usable App Group it reports nothing,
  /// since it can neither queue events where the app sees them nor knows the
  /// subscription.
  public convenience init(appGroupIn bundle: Bundle = .main) {
    self.init(queue: EventQueue.forAppGroup(in: bundle), sharedStateStore: SharedStateStore.forAppGroup(in: bundle))
  }

  /// Queues `event` for `endpoint`, stamped with the shared subscription, and
  /// sends it once. Without a shared subscription it only queues it.
  /// `completion` runs once that's done, on a background queue, so an
  /// extension can wait for it before handing iOS the notification.
  public func report(_ event: [String: Any], to endpoint: EventEndpoint, completion: @escaping () -> Void = {}) {
    report([event], to: endpoint, completion: completion)
  }

  /// Queues each of `events` for `endpoint`, stamped with the shared
  /// subscription, and sends them together in one request, like
  /// `report(_:to:completion:)` does for one.
  public func report(_ events: [[String: Any]], to endpoint: EventEndpoint, completion: @escaping () -> Void = {}) {
    let state = sharedStateStore?.read()
    let names = events.compactMap { queue?.add(endpoint: endpoint, subscriptionId: state?.subscriptionId, event: $0) }
    guard let state, !events.isEmpty else {
      completion()
      return
    }
    // Sent even if some couldn't be queued: one try is better than none.
    sender.send(events, to: endpoint, for: state) { [queue] outcome in
      if outcome != .kept, !names.isEmpty {
        queue?.remove(names)
      }
      completion()
    }
  }

  /// Formats `date` as the backend's `occurred_at`: ISO 8601 with
  /// milliseconds and the offset of `timeZone`, e.g.
  /// `2026-10-07T11:30:00.123+02:00`.
  public static func occurredAt(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    formatter.timeZone = timeZone
    return formatter.string(from: date)
  }
}
