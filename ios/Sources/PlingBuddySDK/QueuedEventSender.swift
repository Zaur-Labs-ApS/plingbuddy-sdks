import Foundation
import PlingBuddyExtension

/// Sends what waits in the `EventQueue`, retrying across rounds; the one-shot
/// reporters only try once. One round runs at a time, and asking for a round
/// while one runs gives exactly one more round after it.
@MainActor
final class QueuedEventSender {
  private static let batchSize = 100
  private let store: StateStore
  private let queue: EventQueue
  private let client: BackendClient
  private let clock: Clock
  private let reporter: ErrorReporter
  private var running = false
  private var again = false
  private var rounds: Task<Void, Never>?
  private var retryTask: Task<Void, Never>?

  init(store: StateStore, queue: EventQueue, client: BackendClient, clock: Clock, reporter: ErrorReporter) {
    self.store = store
    self.queue = queue
    self.client = client
    self.clock = clock
    self.reporter = reporter
  }

  func requestRound() {
    guard !running else {
      again = true
      return
    }
    running = true
    rounds = Task { @MainActor in
      repeat {
        again = false
        await round()
      } while again
      running = false
    }
  }

  /// Waits until the rounds running now are done, so their requests got an
  /// answer. A round that starts while a deletion is pending sends nothing, so
  /// the recipient's delete can follow.
  func awaitRunningRounds() async {
    guard running, let rounds else { return }
    await rounds.value
  }

  /// Sends every queued event of the accepted installation, per endpoint,
  /// notifications first, in batches of at most 100. Without an accepted
  /// installation the events wait. Events stamped with another installation
  /// are removed unsent.
  private func round() async {
    guard let credentials = store.read({ EventCredentials.from($0) }) ?? nil, !credentials.deletionPending else { return }
    let pending = queue.pending()
    let stale = pending.filter { $0.installationId != nil && $0.installationId != credentials.installationId }
    if !stale.isEmpty { queue.remove(stale.map(\.name)) }
    let current = pending.filter { $0.installationId == nil || $0.installationId == credentials.installationId }
    for endpoint in [EventEndpoint.notifications, .devices] {
      let events = current.filter { $0.endpoint == endpoint }
      for start in stride(from: 0, to: events.count, by: Self.batchSize) {
        let batch = Array(events[start..<min(start + Self.batchSize, events.count)])
        guard await send(batch, to: endpoint, credentials: credentials) else { break }
      }
    }
  }

  /// Sends one batch; answers whether the endpoint may go on.
  private func send(_ batch: [QueuedEvent], to endpoint: EventEndpoint, credentials: EventCredentials) async -> Bool {
    let body: [String: Any] = [
      "application_id": credentials.applicationId,
      "installation_id": credentials.installationId,
      "installation_secret": credentials.installationSecret,
      "events": batch.map(\.event),
    ]
    let request = HttpRequest(method: "POST", url: credentials.baseUrl + "sdk/v1/events/\(endpoint.rawValue)/", body: Json.objectText(body))
    switch await client.send(request, budget: .events) {
    case .answered(let response):
      // A 400 is a batch the backend will never take, so it's dropped like a stored one.
      if (200...299).contains(response.status) || response.status == 400 {
        queue.remove(batch.map(\.name))
        return true
      }
      if response.status >= 500 { reporter.report(.serverError, "The service couldn't take the events; they're kept") }
      return false
    case .unreachable:
      reporter.report(.unreachable, "The service couldn't be reached; the events are kept")
      return false
    case .rateLimited(let wait):
      reporter.report(.rateLimited, "The service rate limited the events; they're kept")
      retry(after: wait)
      return false
    }
  }

  /// One timer: a newer wait replaces it.
  private func retry(after milliseconds: Int64) {
    retryTask?.cancel()
    let clock = clock
    retryTask = Task { @MainActor [weak self] in
      do { try await clock.sleep(milliseconds: milliseconds) } catch { return }
      self?.requestRound()
    }
  }
}
