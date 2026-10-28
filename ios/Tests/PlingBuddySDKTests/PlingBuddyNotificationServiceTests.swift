import UserNotifications
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

class PlingBuddyNotificationServiceTests: XCTestCase {
  private var suiteName: String!
  private var defaults: UserDefaults!

  private var directory: URL!
  private var queue: EventQueue!

  override func setUp() {
    suiteName = "plingbuddy_tests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    StubURLProtocol.answer = .success(204)
    StubURLProtocol.holdsRequests = false
    StubURLProtocol.requests = []
    StubURLProtocol.redirectsTo = nil
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    queue = EventQueue(directory: directory)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: directory)
  }

  private let credentials = EventCredentials(
    applicationId: "application-id",
    baseUrl: "https://example.com/push/",
    installationId: "installation-id",
    installationSecret: "installation-secret"
  )

  // MARK: - Location

  private func location(appGroup: String?, isExtension: Bool, container: URL?, messages: inout [String]) -> StateLocation? {
    var logged: [String] = []
    let location = StateLocation.resolve(
      appGroup: appGroup, hostBundleId: "dk.example.app", isExtension: isExtension,
      containerURL: { _ in container }, applicationSupport: directory.appendingPathComponent("support", isDirectory: true),
      log: { logged.append($0) })
    messages += logged
    return location
  }

  func testWithoutAnAppGroupTheAppKeepsItsStateInApplicationSupportAndTheExtensionHasNone() {
    var messages: [String] = []

    for appGroup in [nil, "", "  "] {
      let app = location(appGroup: appGroup, isExtension: false, container: directory, messages: &messages)
      XCTAssertEqual(app?.stateFile.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "support")
      XCTAssertNil(location(appGroup: appGroup, isExtension: true, container: directory, messages: &messages))
    }
    // The app has no extension, which is fine.
    XCTAssertEqual(messages, [])
  }

  func testAnAppGroupSharesTheStateAndQueueAndNamesThemAfterTheHostApp() {
    var messages: [String] = []

    let app = location(appGroup: "group.example", isExtension: false, container: directory, messages: &messages)
    let appExtension = location(appGroup: "group.example", isExtension: true, container: directory, messages: &messages)

    XCTAssertEqual(app?.stateFile, appExtension?.stateFile)
    XCTAssertEqual(app?.eventDirectory, appExtension?.eventDirectory)
    XCTAssertTrue(app?.stateFile.lastPathComponent.contains("dk.example.app") == true)
    XCTAssertEqual(app?.eventDirectory.lastPathComponent, "dk.example.app")
    XCTAssertNotNil(app?.fileToMove, "a state from before the App Group moves into it")
    XCTAssertEqual(messages, [])
  }

  func testAnAppGroupThatCantBeOpenedIsLoggedOnce() {
    var messages: [String] = []
    StateLocation.loggedUnavailableContainer = false

    for _ in 0..<2 {
      XCTAssertNil(location(appGroup: "group.example", isExtension: true, container: nil, messages: &messages))
    }

    XCTAssertEqual(messages.count, 1)
    XCTAssertTrue(messages[0].contains("group.example"))
  }

  // MARK: - Pushes

  private func request(userInfo: [AnyHashable: Any]) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = "Title"
    content.body = "Body"
    content.userInfo = userInfo
    return UNNotificationRequest(identifier: "request", content: content, trigger: nil)
  }

  func testReadsTheNotificationId() {
    let userInfo: [AnyHashable: Any] = ["aps": ["alert": ["title": "Title"]], "notification_id": "a-notification-id"]

    XCTAssertEqual(PlingBuddyNotificationService.notificationId(from: userInfo), "a-notification-id")
  }

  func testAPushWithoutAUsableNotificationIdHasNone() {
    let payloads: [[AnyHashable: Any]] = [
      ["aps": ["alert": "Hello"]],
      ["notification_id": ""],
      ["notification_id": "  "],
      ["notification_id": 42],
      // Only the top-level key counts.
      ["aps": ["notification_id": "a-notification-id"]],
    ]

    for userInfo in payloads {
      XCTAssertNil(PlingBuddyNotificationService.notificationId(from: userInfo), "\(userInfo)")
    }
  }

  func testShowsTheServicesPushUnchanged() {
    let helper = PlingBuddyNotificationService()
    var delivered: [UNNotificationContent] = []

    let handled = helper.didReceive(request(userInfo: ["notification_id": "a-notification-id"])) {
      delivered.append($0)
    }

    XCTAssertTrue(handled)
    XCTAssertEqual(delivered.count, 1)
    XCTAssertEqual(delivered.first?.title, "Title")
    XCTAssertEqual(delivered.first?.body, "Body")
    XCTAssertEqual(delivered.first?.userInfo["notification_id"] as? String, "a-notification-id")
  }

  func testLeavesAnotherSendersPushToTheCaller() {
    let helper = PlingBuddyNotificationService()
    var deliveries = 0

    let handled = helper.didReceive(request(userInfo: ["aps": ["alert": "Hello"]])) { _ in deliveries += 1 }
    helper.serviceExtensionTimeWillExpire()

    XCTAssertFalse(handled)
    XCTAssertEqual(deliveries, 0)
  }

  // MARK: - Reporting received

  private let notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"

  /// A helper reporting to `queue` and the stubbed network, with the state
  /// shared unless `shared` is false.
  private func reportingHelper(deliveryCap: TimeInterval = 5, shared: Bool = true) -> PlingBuddyNotificationService {
    let accepted = shared ? credentials : nil
    let queue = queue
    return PlingBuddyNotificationService(
      makeReporter: {
        EventReporter(
          queue: queue,
          readCredentials: { accepted },
          sender: EventSender(session: StubURLProtocol.session())
        )
      },
      deliveryCap: deliveryCap
    )
  }

  func testReportsReceivedThenDelivers() {
    let helper = reportingHelper()
    let delivered = expectation(description: "delivered")

    let handled = helper.didReceive(request(userInfo: ["notification_id": notificationId])) { content in
      XCTAssertEqual(content.title, "Title")
      delivered.fulfill()
    }

    XCTAssertTrue(handled)
    wait(for: [delivered], timeout: 5)
    XCTAssertEqual(StubURLProtocol.requests.count, 1)
    let events = StubURLProtocol.requests.first?.body["events"] as? [[String: Any]]
    XCTAssertEqual(events?.first?["event_type"] as? String, "received")
    XCTAssertEqual(events?.first?["notification_id"] as? String, notificationId)
    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testWaitsForTheSendBeforeDelivering() {
    StubURLProtocol.holdsRequests = true
    let helper = reportingHelper(deliveryCap: 30)
    let delivered = expectation(description: "delivered")
    delivered.isInverted = true

    _ = helper.didReceive(request(userInfo: ["notification_id": notificationId])) { _ in delivered.fulfill() }

    wait(for: [delivered], timeout: 0.5)
  }

  func testDeliversAtTheCapWhenTheSendDoesntFinish_andKeepsTheEvent() {
    StubURLProtocol.holdsRequests = true
    let helper = reportingHelper(deliveryCap: 0.2)
    let delivered = expectation(description: "delivered")

    _ = helper.didReceive(request(userInfo: ["notification_id": notificationId])) { _ in delivered.fulfill() }

    wait(for: [delivered], timeout: 5)
    XCTAssertEqual(queue.pending().map { $0.event["event_type"] as? String }, ["received"])
    XCTAssertEqual(queue.pending().first?.installationId, "installation-id")
  }

  func testDeliversWhenTimeRunsOutBeforeTheSendOrTheCap() {
    StubURLProtocol.holdsRequests = true
    let helper = reportingHelper(deliveryCap: 30)
    var deliveries = 0

    _ = helper.didReceive(request(userInfo: ["notification_id": notificationId])) { _ in deliveries += 1 }
    helper.serviceExtensionTimeWillExpire()

    XCTAssertEqual(deliveries, 1)
  }

  func testDeliversOnceWhenTheSendTheCapAndTheTimeoutRace() {
    let helper = reportingHelper(deliveryCap: 0)
    let lock = NSLock()
    var deliveries = 0
    let settled = expectation(description: "settled")

    _ = helper.didReceive(request(userInfo: ["notification_id": notificationId])) { _ in
      lock.lock()
      deliveries += 1
      lock.unlock()
    }
    DispatchQueue.concurrentPerform(iterations: 8) { _ in helper.serviceExtensionTimeWillExpire() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { settled.fulfill() }

    wait(for: [settled], timeout: 5)
    lock.lock()
    XCTAssertEqual(deliveries, 1)
    lock.unlock()
  }

  func testWithoutAnAcceptedInstallation_queuesReceivedAndDeliversRightAway() {
    let helper = reportingHelper(shared: false)
    var deliveries = 0

    _ = helper.didReceive(request(userInfo: ["notification_id": notificationId])) { _ in deliveries += 1 }

    XCTAssertEqual(deliveries, 1)
    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    XCTAssertEqual(queue.pending().count, 1)
    XCTAssertNil(queue.pending().first?.installationId)
  }

  func testAnIdThatIsntAUuidIsDeliveredRightAwayAndNotReported() {
    let helper = reportingHelper()
    var deliveries = 0

    let handled = helper.didReceive(request(userInfo: ["notification_id": "a-notification-id"])) { _ in deliveries += 1 }

    XCTAssertTrue(handled)
    XCTAssertEqual(deliveries, 1)
    XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testDeliversOnceWhenTimeRunsOutAfterwards() {
    let helper = PlingBuddyNotificationService()
    var deliveries = 0

    _ = helper.didReceive(request(userInfo: ["notification_id": "a-notification-id"])) { _ in deliveries += 1 }
    helper.serviceExtensionTimeWillExpire()

    XCTAssertEqual(deliveries, 1)
  }
}
