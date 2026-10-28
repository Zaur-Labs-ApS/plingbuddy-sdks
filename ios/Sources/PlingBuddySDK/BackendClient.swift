import Foundation

/// The backend's two rate-limit budgets: a 429 pauses only its own.
enum Budget {
  case registration
  case events
}

/// What became of a request.
enum BackendResult {
  /// The backend answered with a status other than 429.
  case answered(HttpResponse)
  /// The backend couldn't be reached, or didn't answer in time, also after the in-call retries.
  case unreachable(reason: String)
  /// Rate limited: by a 429 now, or by an earlier one whose wait isn't over, in which case nothing was sent.
  case rateLimited(waitMilliseconds: Int64)
}

/// Sends requests to the backend with a timeout per attempt and in-call
/// retries, and keeps the rate-limit pauses. Every request the SDK makes is
/// idempotent, so a request that may have reached the backend can be sent again.
@MainActor
final class BackendClient {
  nonisolated static let defaultTimeoutMilliseconds: Int64 = 20_000
  nonisolated static let defaultRetryDelays: [Int64] = [500, 2_000]
  private static let retriedStatuses: Set<Int> = [502, 503, 504]
  private static let minimumWait: Int64 = 1_000
  private static let maximumWait: Int64 = 3_600_000
  private static let defaultWait: Int64 = 60_000

  private let transport: HttpTransport
  private let clock: Clock
  private let timeoutMilliseconds: Int64
  private let retryDelays: [Int64]
  private var pausedUntil: [Budget: Date] = [:]

  init(transport: HttpTransport, clock: Clock, timeoutMilliseconds: Int64 = defaultTimeoutMilliseconds, retryDelays: [Int64] = defaultRetryDelays) {
    self.transport = transport
    self.clock = clock
    self.timeoutMilliseconds = timeoutMilliseconds
    self.retryDelays = retryDelays
  }

  /// Sends `request` under `budget`. A network error, a timeout, a 502, 503
  /// or 504 is retried after each of the retry delays. A 429 is never retried
  /// in the call: it pauses the budget for its `Retry-After`, and while a
  /// budget is paused its requests aren't sent. A pause ends at its deadline.
  func send(_ request: HttpRequest, budget: Budget) async -> BackendResult {
    if let remaining = remainingPause(budget) { return .rateLimited(waitMilliseconds: remaining) }
    var attempt = 0
    while true {
      let transport = transport
      let outcome: Result<HttpResponse, Error>? = await withTimeout(milliseconds: timeoutMilliseconds, clock: clock) {
        do { return .success(try await transport.execute(request)) } catch { return .failure(error) }
      }
      if Task.isCancelled { return .unreachable(reason: "cancelled") }
      let response = try? outcome?.get()
      let retryable = response.map { Self.retriedStatuses.contains($0.status) } ?? true
      if retryable, attempt < retryDelays.count {
        do { try await clock.sleep(milliseconds: retryDelays[attempt]) } catch { return .unreachable(reason: "cancelled") }
        attempt += 1
        continue
      }
      guard let response else {
        // Only the error's type is kept: a platform message can hold a header value or the URL.
        if case .failure(let error) = outcome { return .unreachable(reason: String(describing: type(of: error))) }
        return .unreachable(reason: "no answer")
      }
      if response.status == 429 {
        let wait = Self.retryAfterMilliseconds(response.headers["retry-after"])
        pause(budget, until: clock.now.addingTimeInterval(Double(wait) / 1000))
        return .rateLimited(waitMilliseconds: wait)
      }
      return .answered(response)
    }
  }

  private func remainingPause(_ budget: Budget) -> Int64? {
    guard let until = pausedUntil[budget] else { return nil }
    let remaining = Int64((until.timeIntervalSince(clock.now) * 1000).rounded(.up))
    // The pause is over at its deadline; a paused request waits at least a second.
    return remaining <= 0 ? nil : max(remaining, Self.minimumWait)
  }

  /// A shorter wait never cuts a longer one short.
  private func pause(_ budget: Budget, until: Date) {
    pausedUntil[budget] = max(pausedUntil[budget] ?? .distantPast, until)
  }

  /// Reads `Retry-After` as whole seconds. A missing or unreadable value (an
  /// HTTP date, a fraction, a negative or an overflowing number) means 60 s;
  /// the wait is kept within 1 s and 1 hour.
  static func retryAfterMilliseconds(_ header: String?) -> Int64 {
    guard let header else { return defaultWait }
    let trimmed = header.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII), trimmed.allSatisfy(\.isNumber) else { return defaultWait }
    guard let seconds = Int64(trimmed) else { return defaultWait }
    let milliseconds = seconds > maximumWait / 1000 ? maximumWait : seconds * 1000
    return min(max(milliseconds, minimumWait), maximumWait)
  }
}
