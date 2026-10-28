import UserNotifications
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

@MainActor
class AppNotificationEventsTests: XCTestCase {
  private var directory: URL!
  private var queue: EventQueue!
  private var events: AppNotificationEvents!
  private var savedEvents: AppNotificationEvents!

  private let notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"
  private let installation = EventCredentials(
    applicationId: "application-id", baseUrl: "https://example.com/push/", installationId: "installation-id",
    installationSecret: "installation-secret")
  private let now = Date(timeIntervalSince1970: 1_791_365_500)
  private let deliveredAt = Date(timeIntervalSince1970: 1_791_365_400)

  override func setUp() async throws {
    StubURLProtocol.answer = .success(204)
    StubURLProtocol.holdsRequests = false
    StubURLProtocol.requests = []
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    queue = EventQueue(directory: directory)
    events = makeEvents(credentials: nil)
    savedEvents = AppNotificationEvents.shared
    ForegroundPresentation.showInForeground = nil
  }

  override func tearDown() async throws {
    AppNotificationEvents.shared = savedEvents
    ForegroundPresentation.showInForeground = nil
    try? FileManager.default.removeItem(at: directory)
  }

  private func makeEvents(
    credentials: EventCredentials?,
    reportedIds: ReportedNotificationIds = ReportedNotificationIds(file: nil)
  ) -> AppNotificationEvents {
    AppNotificationEvents(
      queue: queue,
      readCredentials: { credentials },
      sender: EventSender(session: StubURLProtocol.session()),
      reportedIds: reportedIds,
      now: { [now] in now }
    )
  }

  private func notification(id: String? = nil, request: String = "request") -> NotificationSnapshot {
    NotificationSnapshot(userInfo: ["notification_id": id ?? notificationId], requestIdentifier: request, date: deliveredAt)
  }

  private func queued() -> [QueuedEvent] {
    events.waitForWork()
    return queue.pending()
  }

  /// The `event_type`s of `queued`, sorted: events queued in the same
  /// millisecond have no order.
  private func types(_ queued: [QueuedEvent]) -> [String] {
    queued.compactMap { $0.event["event_type"] as? String }.sorted()
  }

  private func event(_ eventType: String, in queued: [QueuedEvent]) -> [String: Any]? {
    queued.first { $0.event["event_type"] as? String == eventType }?.event
  }

  // MARK: - willPresent

  func testAHiddenNotificationIsReportedSuppressedInTheForeground() {
    XCTAssertEqual(events.willPresent(notification()), [])

    let event = queued().first?.event
    XCTAssertEqual(event?["event_type"] as? String, "suppressed")
    XCTAssertEqual(event?["reason"] as? String, "foreground")
    XCTAssertEqual(event?["occurred_at"] as? String, EventReporter.occurredAt(now))
  }

  func testAShownNotificationIsReportedDisplayed_andATapThenOnlyOpened() {
    ForegroundPresentation.showInForeground = true

    _ = events.willPresent(notification())
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    XCTAssertEqual(types(queued()), ["displayed", "opened"])
  }

  // MARK: - didReceive

  func testATapReportsDisplayedAtDeliveryThenOpened() {
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    let queued = queued()
    XCTAssertEqual(types(queued), ["displayed", "opened"])
    XCTAssertEqual(event("displayed", in: queued)?["occurred_at"] as? String, EventReporter.occurredAt(deliveredAt))
    XCTAssertEqual(event("opened", in: queued)?["occurred_at"] as? String, EventReporter.occurredAt(now))
  }

  func testTheSameResponseIsReportedOnce() {
    // A tap that launched the app can arrive through the scene and the delegate.
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    XCTAssertEqual(types(queued()), ["displayed", "opened"])
  }

  func testADismissalIsntReportedOpened() {
    events.didReceive(notification(), actionIdentifier: UNNotificationDismissActionIdentifier)

    XCTAssertEqual(types(queued()), [])
  }

  func testAnIdThatIsntAUuidIsntReported() {
    events.didReceive(notification(id: "id-1"), actionIdentifier: UNNotificationDefaultActionIdentifier)
    _ = events.willPresent(notification(id: "id-1", request: "other"))

    XCTAssertEqual(types(queued()), [])
  }

  func testATapIsSentInOneRequestUnderTheAcceptedInstallation() {
    events = makeEvents(credentials: installation)

    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    let sent = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.queue.pending().isEmpty }, object: nil)
    wait(for: [sent], timeout: 5)
    let sentEvents = StubURLProtocol.requests.first?.body["events"] as? [[String: Any]]
    XCTAssertEqual(StubURLProtocol.requests.count, 1)
    XCTAssertEqual(sentEvents?.compactMap { $0["event_type"] as? String }, ["displayed", "opened"])
  }

  // MARK: - Notification Center

  func testQueuesDisplayedForDeliveredNotificationsNotReportedYet() async {
    let other = "6a1d7f3f-9e1b-4a54-8b62-2d7f1f1b8c3e"
    events = makeEvents(credentials: installation)
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)
    let count = await events.queueDisplayed(delivered: [notification(), notification(id: other, request: "other")])

    XCTAssertEqual(count, 1)
    let displayed = queued().filter { $0.event["notification_id"] as? String == other }
    XCTAssertEqual(types(displayed), ["displayed"])
    XCTAssertEqual(displayed.first?.installationId, "installation-id")
    XCTAssertEqual(displayed.first?.event["occurred_at"] as? String, EventReporter.occurredAt(deliveredAt))
  }

  func testQueuesEachDeliveredNotificationOnce() async {
    let first = await events.queueDisplayed(delivered: [notification()])
    let second = await events.queueDisplayed(delivered: [notification()])

    XCTAssertEqual(first, 1)
    XCTAssertEqual(second, 0)
    XCTAssertEqual(types(queued()), ["displayed"])
  }

  func testAnswersOnlyOnceTheEventsAreQueued() async {
    _ = await events.queueDisplayed(delivered: [notification()])

    // Read without waiting for the background work: the round after the answer reads the queue right away.
    XCTAssertEqual(queue.pending().count, 1)
  }

  func testForgetsNotificationsNoLongerDelivered() async {
    let file = directory.appendingPathComponent("reported.json")
    events = makeEvents(credentials: nil, reportedIds: ReportedNotificationIds(file: file))
    _ = await events.queueDisplayed(delivered: [notification()])
    XCTAssertTrue(ReportedNotificationIds(file: file).contains(notificationId))

    _ = await events.queueDisplayed(delivered: [])

    XCTAssertFalse(ReportedNotificationIds(file: file).contains(notificationId))
  }

  func testRemembersReportedIdsAcrossLaunches() async {
    let file = directory.appendingPathComponent("reported.json")
    events = makeEvents(credentials: nil, reportedIds: ReportedNotificationIds(file: file))
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    let relaunched = makeEvents(credentials: nil, reportedIds: ReportedNotificationIds(file: file))
    let count = await relaunched.queueDisplayed(delivered: [notification()])

    XCTAssertEqual(count, 0)
  }
}
