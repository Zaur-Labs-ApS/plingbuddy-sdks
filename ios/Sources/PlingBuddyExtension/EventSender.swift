import Foundation

/// What became of a batch of events sent to the backend.
public enum SendOutcome {
  /// Stored (any 2xx): drop the batch.
  case sent
  /// Refused with a 400, which sending it again would get too: drop the batch.
  case rejected
  /// Not stored, e.g. offline, a timeout or a 5xx: keep the batch for later.
  case kept
}

/// Sends a batch of events to the backend once, without retrying: only the
/// brain's retrying sender retries, from what's left in the `EventQueue`.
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
    return makeSession(configuration: configuration)
  }()

  /// A session that never follows a redirect, so the installation secret only
  /// goes to the configured host; the redirect itself counts as kept.
  static func makeSession(configuration: URLSessionConfiguration) -> URLSession {
    URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
  }

  /// Creates a sender on the process's shared session.
  public convenience init() {
    self.init(session: Self.sharedSession)
  }

  /// Sends `events` for `endpoint` under the application and installation in
  /// `credentials`, and calls `completion` with the outcome, on a background queue.
  public func send(
    _ events: [[String: Any]],
    to endpoint: EventEndpoint,
    for credentials: EventCredentials,
    completion: @escaping (SendOutcome) -> Void
  ) {
    let body: [String: Any] = [
      "application_id": credentials.applicationId,
      "installation_id": credentials.installationId,
      "installation_secret": credentials.installationSecret,
      "events": events,
    ]
    guard
      let url = URL(string: "sdk/v1/events/\(endpoint.rawValue)/", relativeTo: URL(string: credentials.baseUrl)),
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
      // The same successes the retrying sender accepts, so both treat an answer alike.
      switch status {
      case 200...299: completion(.sent)
      case 400: completion(.rejected)
      default: completion(.kept)
      }
    }.resume()
  }
}

/// Answers every redirect with "don't follow".
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

/// Reports events the native side sees, such as a push being received in the
/// Notification Service Extension: the entry point for the hooks.
///
/// Each event is queued first, so it survives the process being killed, then
/// sent once right away. It's removed from the queue if the backend stored or
/// refused it; otherwise it waits for the brain's retrying sender, which sends
/// what's left on the next launch or foreground.
public final class EventReporter {
  private let queue: EventQueue?
  private let readCredentials: () -> EventCredentials?
  private let sender: EventSender

  /// Creates a reporter that queues events in `queue`, stamps them with the
  /// accepted installation `readCredentials` reads from the state file, and
  /// sends them with `sender`. Without a queue events are sent once but not
  /// queued; without credentials they're only queued, unstamped.
  public init(queue: EventQueue?, readCredentials: @escaping () -> EventCredentials?, sender: EventSender = EventSender()) {
    self.queue = queue
    self.readCredentials = readCredentials
    self.sender = sender
  }

  /// A reporter on this process's state file and queue (`StateLocation.current`).
  /// Without a location, such as an extension without a usable App Group, it
  /// reports nothing.
  public static func forCurrentProcess() -> EventReporter {
    guard let location = StateLocation.current() else { return EventReporter(queue: nil, readCredentials: { nil }) }
    return EventReporter(queue: .at(location), readCredentials: { EventCredentials.from(StateFile.read(location.stateFile)) })
  }

  /// Queues `event` for `endpoint`, stamped with the accepted installation,
  /// and sends it once. Without one it only queues it.
  /// `completion` runs once that's done, on a background queue, so an
  /// extension can wait for it before handing iOS the notification.
  public func report(_ event: [String: Any], to endpoint: EventEndpoint, completion: @escaping () -> Void = {}) {
    report([event], to: endpoint, completion: completion)
  }

  /// Queues each of `events` for `endpoint`, stamped with the accepted
  /// installation, and sends them together in one request, like
  /// `report(_:to:completion:)` does for one.
  public func report(_ events: [[String: Any]], to endpoint: EventEndpoint, completion: @escaping () -> Void = {}) {
    let credentials = readCredentials()
    let names = events.compactMap { queue?.add(endpoint: endpoint, installationId: credentials?.installationId, event: $0) }
    guard let credentials, !credentials.deletionPending, !events.isEmpty else {
      completion()
      return
    }
    // Sent even if some couldn't be queued: one try is better than none.
    sender.send(events, to: endpoint, for: credentials) { [queue] outcome in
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
