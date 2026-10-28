import XCTest

@testable import PlingBuddySDK

@MainActor
final class BackendClientTests: XCTestCase {
  private let request = HttpRequest(method: "PUT", url: "https://example.com/sdk/v1/installations/id/", body: "{}")

  /// Answers `statuses` in order (nil for a network error), then 204.
  @MainActor
  private final class ScriptedTransport: HttpTransport {
    var statuses: [Int?]
    var requests = 0
    var retryAfter = "30"
    init(_ statuses: [Int?]) { self.statuses = statuses }

    func execute(_ request: HttpRequest) async throws -> HttpResponse {
      requests += 1
      guard !statuses.isEmpty else { return HttpResponse(status: 204, body: "") }
      guard let status = statuses.removeFirst() else { throw URLError(.notConnectedToInternet) }
      return HttpResponse(status: status, body: "", headers: status == 429 ? ["retry-after": retryAfter] : [:])
    }
  }

  private func client(_ transport: HttpTransport, clock: Clock) -> BackendClient {
    BackendClient(transport: transport, clock: clock, retryDelays: [0, 0])
  }

  private func status(_ result: BackendResult) -> Int? {
    if case .answered(let response) = result { return response.status }
    return nil
  }

  func testATransientFailureIsRetriedInTheCall() async {
    for status in [nil, 502, 503, 504] as [Int?] {
      let transport = ScriptedTransport([status])

      let result = await client(transport, clock: SystemClock()).send(request, budget: .registration)

      XCTAssertEqual(self.status(result), 204, "after \(String(describing: status))")
      XCTAssertEqual(transport.requests, 2)
    }
  }

  func testAnAnswerThatWouldBeTheSameAgainIsNotRetried() async {
    for status in [400, 404, 409, 500] {
      let transport = ScriptedTransport([status])

      let result = await client(transport, clock: SystemClock()).send(request, budget: .registration)

      XCTAssertEqual(self.status(result), status)
      XCTAssertEqual(transport.requests, 1, "after \(status)")
    }
  }

  func testARateLimitPausesOnlyItsOwnBudgetAndAPausedRequestWaitsAtLeastASecond() async {
    let transport = ScriptedTransport([429])
    let clock = SteppedClock()
    let client = client(transport, clock: clock)

    guard case .rateLimited(let wait) = await client.send(request, budget: .registration) else { return XCTFail("not rate limited") }
    XCTAssertEqual(wait, 30_000)
    clock.offset = 29.5

    guard case .rateLimited(let remaining) = await client.send(request, budget: .registration) else { return XCTFail("not paused") }
    XCTAssertEqual(remaining, 1_000)
    let events = await client.send(request, budget: .events)
    XCTAssertEqual(status(events), 204)
    XCTAssertEqual(transport.requests, 2, "the paused request wasn't sent")
    clock.offset = 30
    let afterPause = await client.send(request, budget: .registration)
    XCTAssertEqual(status(afterPause), 204, "the pause ends at its deadline")
  }

  func testAShorterWaitNeverCutsALongerOneShort() async {
    /// Holds the first request until released, then answers it a 5 s pause; every later one a 60 s pause.
    @MainActor
    final class HeldTransport: HttpTransport {
      var sent = 0
      var release: CheckedContinuation<Void, Never>?
      func execute(_ request: HttpRequest) async throws -> HttpResponse {
        sent += 1
        if sent == 1 {
          await withCheckedContinuation { release = $0 }
          return HttpResponse(status: 429, body: "", headers: ["retry-after": "5"])
        }
        return HttpResponse(status: 429, body: "", headers: ["retry-after": "60"])
      }
    }
    let transport = HeldTransport()
    let clock = SteppedClock()
    let client = client(transport, clock: clock)

    let slow = Task { @MainActor in await client.send(request, budget: .events) }
    for _ in 0..<10 { await Task.yield() }
    _ = await client.send(request, budget: .events)
    transport.release?.resume()
    _ = await slow.value
    clock.offset = 10

    guard case .rateLimited = await client.send(request, budget: .events) else { return XCTFail("the pause was cut short") }
    XCTAssertEqual(transport.sent, 2, "the 60 s pause still holds after the in-flight request's 5 s")
  }

  func testAnOverflowingRetryAfterIsReadAsAnHourOrTheDefault() {
    XCTAssertEqual(BackendClient.retryAfterMilliseconds("9223372036854775807"), 3_600_000)
    XCTAssertEqual(BackendClient.retryAfterMilliseconds("99999999999999999999"), 60_000)
    XCTAssertEqual(BackendClient.retryAfterMilliseconds(" 7 "), 7_000)
  }

  func testATransportErrorKeepsOnlyItsType() async {
    // A platform error's description can hold a header value, such as the identity token.
    struct HeaderRefused: Error, CustomStringConvertible {
      var description: String { "Unexpected char in header value: secret-token" }
    }
    final class Refusing: HttpTransport {
      func execute(_ request: HttpRequest) async throws -> HttpResponse { throw HeaderRefused() }
    }

    let result = await BackendClient(transport: Refusing(), clock: SystemClock(), retryDelays: []).send(request, budget: .registration)

    guard case .unreachable(let reason) = result else { return XCTFail("not unreachable") }
    XCTAssertFalse(reason.contains("secret-token"))
  }
}

/// A clock whose time the test sets; nothing sleeps on it.
final class SteppedClock: Clock {
  let start = Date(timeIntervalSince1970: 1_790_000_000)
  var offset: TimeInterval = 0
  var now: Date { start.addingTimeInterval(offset) }
  func sleep(milliseconds: Int64) async throws {}
}
