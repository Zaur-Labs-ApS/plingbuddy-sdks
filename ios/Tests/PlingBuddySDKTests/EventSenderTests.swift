import UserNotifications
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

// Tests for sending events once and for the reporter the hooks call, with the
// network replaced by StubURLProtocol.
class EventSenderTests: XCTestCase {
  private var directory: URL!
  private var queue: EventQueue!
  private var credentials: EventCredentials?
  private var reporter: EventReporter!

  private let acceptedInstallation = EventCredentials(
    applicationId: "application-id",
    baseUrl: "https://example.com/push/",
    installationId: "installation-id",
    installationSecret: "installation-secret"
  )
  private let received: [String: Any] = [
    "notification_id": "notification-id",
    "event_type": "received",
    "occurred_at": "2026-10-07T11:30:00.000+02:00",
  ]

  override func setUp() {
    StubURLProtocol.answer = .success(204)
    StubURLProtocol.holdsRequests = false
    StubURLProtocol.requests = []
    StubURLProtocol.redirectsTo = nil
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    queue = EventQueue(directory: directory)
    credentials = nil
    reporter = EventReporter(
      queue: queue,
      readCredentials: { [unowned self] in self.credentials },
      sender: EventSender(session: StubURLProtocol.session())
    )
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
  }

  private func send(_ events: [[String: Any]], to endpoint: EventEndpoint = .notifications) -> SendOutcome? {
    var outcome: SendOutcome?
    let done = expectation(description: "sent")
    EventSender(session: StubURLProtocol.session()).send(events, to: endpoint, for: acceptedInstallation) {
      outcome = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 5)
    return outcome
  }

  func testARedirectIsNeverFollowed_soTheSecretOnlyGoesToTheConfiguredHost() {
    StubURLProtocol.redirectsTo = URL(string: "https://elsewhere.example.org/collect")
    var outcome: SendOutcome?
    let done = expectation(description: "sent")

    EventSender(session: EventSender.makeSession(configuration: StubURLProtocol.configuration())).send([received], to: .notifications, for: acceptedInstallation) {
      outcome = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 5)

    XCTAssertEqual(outcome, .kept)
    XCTAssertEqual(StubURLProtocol.requests.map(\.url.host), ["example.com"])
  }

  private func report(_ event: [String: Any]) {
    let done = expectation(description: "reported")
    reporter.report(event, to: .notifications) { done.fulfill() }
    wait(for: [done], timeout: 5)
  }

  // MARK: - EventSender

  func testSendPostsTheBatchUnderTheBaseUrl() {
    _ = send([received])

    let request = StubURLProtocol.requests.first
    XCTAssertEqual(StubURLProtocol.requests.count, 1)
    XCTAssertEqual(request?.url.absoluteString, "https://example.com/push/sdk/v1/events/notifications/")
    XCTAssertEqual(request?.body["application_id"] as? String, "application-id")
    XCTAssertEqual(request?.body["installation_id"] as? String, "installation-id")
    let events = request?.body["events"] as? [[String: Any]]
    XCTAssertEqual(events?.first?["event_type"] as? String, "received")
  }

  func testSendIsSentOnAny2xxLikeTheRetryingSender() {
    for status in [200, 201, 202, 204] {
      StubURLProtocol.answer = .success(status)

      XCTAssertEqual(send([received]), .sent, "status \(status)")
    }
  }

  func testSendIsRejectedOn400() {
    StubURLProtocol.answer = .success(400)

    XCTAssertEqual(send([received]), .rejected)
  }

  func testSendIsKeptWhenRateLimitedSoNoEventIsDropped() {
    StubURLProtocol.answer = .success(429)

    XCTAssertEqual(send([received]), .kept)
  }

  func testSendIsKeptOn5xxAndOtherStatuses() {
    for status in [500, 502, 503, 404, 302] {
      StubURLProtocol.answer = .success(status)

      XCTAssertEqual(send([received]), .kept, "status \(status)")
    }
  }

  func testSendIsKeptWhenTheBackendCantBeReached() {
    StubURLProtocol.answer = .failure(URLError(.notConnectedToInternet))

    XCTAssertEqual(send([received]), .kept)
  }

  // MARK: - EventReporter

  func testReportSendsTheEventAndRemovesItWhenStored() {
    credentials = acceptedInstallation

    report(received)

    XCTAssertEqual(StubURLProtocol.requests.count, 1)
    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testReportRemovesTheEventWhenRefused() {
    credentials = acceptedInstallation
    StubURLProtocol.answer = .success(400)

    report(received)

    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testReportKeepsTheEventStampedWithTheInstallationWhenNotStored() {
    credentials = acceptedInstallation
    StubURLProtocol.answer = .failure(URLError(.timedOut))

    report(received)

    let queued = queue.pending()
    XCTAssertEqual(queued.count, 1)
    XCTAssertEqual(queued.first?.installationId, "installation-id")
    XCTAssertEqual(queued.first?.event["event_type"] as? String, "received")
  }

  func testReportWhileADeletionIsPendingOnlyQueuesTheEventStampedWithTheInstallation() {
    credentials = EventCredentials(
      applicationId: "application-id", baseUrl: "https://example.com/push/", installationId: "installation-id",
      installationSecret: "installation-secret", deletionPending: true)

    report(received)

    XCTAssertTrue(StubURLProtocol.requests.isEmpty, "nothing may reach the backend under it after the delete")
    XCTAssertEqual(queue.pending().first?.installationId, "installation-id", "so it's removed unsent once the installation is deleted")
  }

  func testReportWithoutAnAcceptedInstallationOnlyQueuesTheEvent() {
    report(received)

    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    XCTAssertEqual(queue.pending().count, 1)
    XCTAssertNil(queue.pending().first?.installationId)
  }

  func testReportWithoutAnAppGroupDoesNothingButStillCompletes() {
    let reporter = EventReporter(
      queue: nil,
      readCredentials: { nil },
      sender: EventSender(session: StubURLProtocol.session())
    )
    let done = expectation(description: "reported")

    reporter.report(received, to: .notifications) { done.fulfill() }

    wait(for: [done], timeout: 1)
    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
  }

  func testReportingSeveralEventsSendsThemInOneRequestAndRemovesThem() {
    credentials = acceptedInstallation
    var displayed = received
    displayed["event_type"] = "displayed"
    let done = expectation(description: "reported")

    reporter.report([received, displayed], to: .notifications) { done.fulfill() }

    wait(for: [done], timeout: 5)
    XCTAssertEqual(StubURLProtocol.requests.count, 1)
    let events = StubURLProtocol.requests.first?.body["events"] as? [[String: Any]]
    XCTAssertEqual(events?.compactMap { $0["event_type"] as? String }, ["received", "displayed"])
    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testReportingSeveralEventsKeepsThemAllWhenNotStored() {
    credentials = acceptedInstallation
    StubURLProtocol.answer = .success(503)
    var displayed = received
    displayed["event_type"] = "displayed"
    let done = expectation(description: "reported")

    reporter.report([received, displayed], to: .notifications) { done.fulfill() }

    wait(for: [done], timeout: 5)
    XCTAssertEqual(queue.pending().map(\.installationId), ["installation-id", "installation-id"])
  }

  func testReportingNoEventsSendsNothingButStillCompletes() {
    credentials = acceptedInstallation
    let done = expectation(description: "reported")

    reporter.report([], to: .notifications) { done.fulfill() }

    wait(for: [done], timeout: 1)
    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
  }

  // MARK: - occurredAt

  func testOccurredAtHasMillisecondsAndTheTimeZonesOffset() {
    let date = Date(timeIntervalSince1970: 1_791_365_400.123)  // 2026-10-07T09:30:00.123Z

    XCTAssertEqual(
      EventReporter.occurredAt(date, timeZone: TimeZone(identifier: "Europe/Copenhagen")!),
      "2026-10-07T11:30:00.123+02:00"
    )
    XCTAssertEqual(EventReporter.occurredAt(date, timeZone: TimeZone(identifier: "UTC")!), "2026-10-07T09:30:00.123Z")
    XCTAssertEqual(EventReporter.occurredAt(date, timeZone: TimeZone(secondsFromGMT: -12_600)!), "2026-10-07T06:00:00.123-03:30")
    XCTAssertEqual(EventReporter.occurredAt(date, timeZone: TimeZone(secondsFromGMT: 19_800)!), "2026-10-07T15:00:00.123+05:30")
  }
}
