import UserNotifications
import XCTest

@testable import PlingBuddyExtension

// Tests for the code the app's Notification Service Extension links: the
// shared state store and the push helper. CocoaPods compiles it into the
// plugin too, which is how these tests reach it. Real App Groups need signed
// builds, so the store runs on a throwaway UserDefaults suite.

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

// Tests for the on-disk event queue the app and its extension share. Each test
// gets a throwaway directory instead of an App Group container.
class EventQueueTests: XCTestCase {
  private var directory: URL!
  private var now = Date()

  override func setUp() {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    now = Date()
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
  }

  private func queue(capacity: Int = 1000) -> EventQueue {
    EventQueue(directory: directory, capacity: capacity, clock: { [unowned self] in self.now })
  }

  private func deviceEvent(_ eventType: String) -> [String: Any] {
    ["event_type": eventType, "occurred_at": "2026-10-07T11:30:00.000+02:00"]
  }

  private func eventTypes(_ events: [QueuedEvent]) -> [String] {
    events.map { $0.event["event_type"] as? String ?? "" }
  }

  private func write(_ name: String, _ contents: String) -> URL {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    FileManager.default.createFile(atPath: url.path, contents: Data(contents.utf8))
    return url
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  func testPendingReturnsWhatAnotherInstanceAdded() {
    queue().add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("app_opened"))

    let event = queue().pending().first

    XCTAssertEqual(queue().pending().count, 1)
    XCTAssertEqual(event?.endpoint, .devices)
    XCTAssertEqual(event?.installationId, "installation-id")
    XCTAssertEqual(event?.event["event_type"] as? String, "app_opened")
    XCTAssertEqual(event?.event["occurred_at"] as? String, "2026-10-07T11:30:00.000+02:00")
  }

  func testPendingKeepsAMissingSubscription() {
    queue().add(endpoint: .notifications, installationId: nil, event: deviceEvent("received"))

    let event = queue().pending().first

    XCTAssertEqual(event?.endpoint, .notifications)
    XCTAssertNotNil(event)
    XCTAssertNil(event?.installationId)
  }

  func testPendingIsOldestFirst() {
    let queue = queue()
    for eventType in ["first", "second", "third"] {
      queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent(eventType))
      now += 0.001
    }

    XCTAssertEqual(eventTypes(queue.pending()), ["first", "second", "third"])
  }

  func testAddingPastTheCapacityDropsTheOldest() {
    let queue = queue(capacity: 2)
    for eventType in ["first", "second", "third"] {
      queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent(eventType))
      now += 0.001
    }

    XCTAssertEqual(eventTypes(queue.pending()), ["second", "third"])
  }

  func testPendingDropsEventsOlderThan30Days() {
    let queue = queue()
    queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("old"))
    now += 24 * 60 * 60
    queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("recent"))

    now += 30 * 24 * 60 * 60 - 1

    XCTAssertEqual(eventTypes(queue.pending()), ["recent"])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
  }

  func testRemoveDeletesOnlyTheNamedEvents() {
    let queue = queue()
    let sent = queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("sent"))
    queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("waiting"))

    queue.remove([sent!])

    XCTAssertEqual(eventTypes(queue.pending()), ["waiting"])
  }

  func testRemoveIgnoresAnEventThatIsAlreadyGone() {
    let queue = queue()
    let sent = queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("sent"))!
    queue.remove([sent])

    queue.remove([sent])

    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testRemoveIgnoresNamesOutsideTheQueue() {
    let outside = directory.appendingPathComponent("keep.json")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: outside.path, contents: Data("{}".utf8))
    let queue = EventQueue(directory: directory.appendingPathComponent("events", isDirectory: true))

    queue.remove(["../keep.json", outside.path])

    XCTAssertTrue(exists(outside))
  }

  func testPendingDeletesUnreadableFiles() {
    let queue = queue()
    queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("readable"))
    let notJson = write("\(Int64(now.timeIntervalSince1970 * 1000))-00000000-0000-0000-0000-000000000001.json", "not json")
    let unknownEndpoint = write(
      "\(Int64(now.timeIntervalSince1970 * 1000))-00000000-0000-0000-0000-000000000002.json",
      #"{"endpoint": "other", "installation_id": null, "event": {}}"#
    )
    let notAnEventName = write("notes.txt", "{}")

    XCTAssertEqual(eventTypes(queue.pending()), ["readable"])
    XCTAssertFalse(exists(notJson))
    XCTAssertFalse(exists(unknownEndpoint))
    XCTAssertFalse(exists(notAnEventName))
  }

  private func temporaryFile(createdAt: Date) -> URL {
    let millis = Int64((createdAt.timeIntervalSince1970 * 1000).rounded(.down))
    return write(String(format: "%013lld", millis) + "-0a1b2c3d-0000-4000-8000-000000000000.json.tmp", "{")
  }

  func testPendingDeletesStaleTemporaryFilesButKeepsFreshOnesByTheTimeInTheirName() {
    let stale = temporaryFile(createdAt: now - 120)
    let fresh = temporaryFile(createdAt: now)
    let unnamed = write("other.json.tmp", "{")

    XCTAssertTrue(queue().pending().isEmpty)
    XCTAssertFalse(exists(stale))
    XCTAssertTrue(exists(fresh))
    XCTAssertFalse(exists(unnamed))
  }

  func testAddReturnsNilForAnEventJsonCantHold() {
    let queue = queue()

    XCTAssertNil(queue.add(endpoint: .devices, installationId: nil, event: ["value": Double.nan]))
    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testAddReturnsNilWhenTheDirectoryCantBeCreated() {
    try? FileManager.default.createDirectory(
      at: directory.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    FileManager.default.createFile(atPath: directory.path, contents: Data("a file".utf8))

    XCTAssertNil(queue().add(endpoint: .devices, installationId: nil, event: deviceEvent("app_opened")))
  }

  func testTheQueueDirectoryIsExcludedFromBackups() throws {
    queue().add(endpoint: .devices, installationId: nil, event: deviceEvent("app_opened"))

    XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
  }

  func testPendingIsEmptyBeforeAnythingWasAdded() {
    XCTAssertTrue(queue().pending().isEmpty)
  }

  func testEventNamesAreTimestampAndLowercaseUuid() {
    XCTAssertTrue(EventQueue.isEventName("1760000000000-0a1b2c3d-0000-4000-8000-000000000000.json"))
    XCTAssertFalse(EventQueue.isEventName("1760000000000-0A1B2C3D-0000-4000-8000-000000000000.json"))
    XCTAssertFalse(EventQueue.isEventName("176000000000-0a1b2c3d-0000-4000-8000-000000000000.json"))
    XCTAssertFalse(EventQueue.isEventName("../1760000000000-0a1b2c3d-0000-4000-8000-0000000000.json"))
    XCTAssertFalse(EventQueue.isEventName("1760000000000-0a1b2c3d-0000-4000-8000-000000000000.json.tmp"))
  }

  func testClearRemovesEveryEvent() {
    let queue = queue()
    queue.add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("stamped"))
    queue.add(endpoint: .devices, installationId: nil, event: deviceEvent("unstamped"))

    queue.clear()

    XCTAssertTrue(queue.pending().isEmpty)
  }
}

/// Answers every request with `answer` instead of the network, and records them.
/// With `holdsRequests`, it records them but never answers, like a backend
/// that doesn't respond.
final class StubURLProtocol: URLProtocol {
  static var answer: Result<Int, URLError> = .success(204)
  static var holdsRequests = false
  static var requests: [(url: URL, body: [String: Any])] = []

  /// A session whose requests this protocol answers.
  static func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: configuration)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    // URLSession hands the body over as a stream.
    var body = Data()
    if let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        body.append(buffer, count: count)
      }
      stream.close()
    }
    let decoded = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    Self.requests.append((url: request.url!, body: decoded))
    if Self.holdsRequests { return }

    switch Self.answer {
    case .success(let status):
      let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    case .failure(let error):
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}
}

// Tests for sending events once and for the reporter the hooks call, with the
// network replaced by StubURLProtocol.
class EventSenderTests: XCTestCase {
  private var directory: URL!
  private var suiteName: String!
  private var queue: EventQueue!
  private var credentials: EventCredentials?
  private var reporter: EventReporter!

  private let state = EventCredentials(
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
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    suiteName = "plingbuddy_tests.\(UUID().uuidString)"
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
    UserDefaults().removePersistentDomain(forName: suiteName)
  }

  private func send(_ events: [[String: Any]], to endpoint: EventEndpoint = .notifications) -> SendOutcome? {
    var outcome: SendOutcome?
    let done = expectation(description: "sent")
    EventSender(session: StubURLProtocol.session()).send(events, to: endpoint, for: state) {
      outcome = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 5)
    return outcome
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

  func testSendIsSentOn200201And204() {
    for status in [200, 201, 204] {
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
    for status in [500, 502, 503, 404, 202] {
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
    credentials = state

    report(received)

    XCTAssertEqual(StubURLProtocol.requests.count, 1)
    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testReportRemovesTheEventWhenRefused() {
    credentials = state
    StubURLProtocol.answer = .success(400)

    report(received)

    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testReportKeepsTheEventStampedWithTheSubscriptionWhenNotStored() {
    credentials = state
    StubURLProtocol.answer = .failure(URLError(.timedOut))

    report(received)

    let queued = queue.pending()
    XCTAssertEqual(queued.count, 1)
    XCTAssertEqual(queued.first?.installationId, "installation-id")
    XCTAssertEqual(queued.first?.event["event_type"] as? String, "received")
  }

  func testReportWithoutASharedSubscriptionOnlyQueuesTheEvent() {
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
    credentials = state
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
    credentials = state
    StubURLProtocol.answer = .success(503)
    var displayed = received
    displayed["event_type"] = "displayed"
    let done = expectation(description: "reported")

    reporter.report([received, displayed], to: .notifications) { done.fulfill() }

    wait(for: [done], timeout: 5)
    XCTAssertEqual(queue.pending().map(\.installationId), ["installation-id", "installation-id"])
  }

  func testReportingNoEventsSendsNothingButStillCompletes() {
    credentials = state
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
  }
}

// Tests for building notification events, which must never put a malformed
// one in a batch: the backend would refuse the whole batch.
class NotificationEventTests: XCTestCase {
  private let notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"
  private let date = Date(timeIntervalSince1970: 1_791_365_400.123)

  func testMakeHasTheIdTypeAndTime() {
    let event = NotificationEvent.make(notificationId: notificationId, type: .received, date: date)

    XCTAssertEqual(event?["notification_id"] as? String, notificationId)
    XCTAssertEqual(event?["event_type"] as? String, "received")
    XCTAssertEqual(event?["occurred_at"] as? String, EventReporter.occurredAt(date))
    XCTAssertNil(event?["reason"])
  }

  func testMakeSendsTheReason() {
    let event = NotificationEvent.make(notificationId: notificationId, type: .suppressed, date: date, reason: .foreground)

    XCTAssertEqual(event?["reason"] as? String, "foreground")
  }

  func testMakeAcceptsTheCanonicalFormInEitherCase() {
    XCTAssertNotNil(NotificationEvent.make(notificationId: notificationId.uppercased(), type: .opened, date: date))
  }

  func testMakeIsNilForAnIdThatIsntAUuid() {
    for id in ["", "id-1", "1-1-1-1-1", "{\(notificationId)}", "\(notificationId) ", String(notificationId.dropFirst())] {
      XCTAssertNil(NotificationEvent.make(notificationId: id, type: .received, date: date), id)
    }
  }

  func testEventTypesHaveTheBackendsNames() {
    let types: [NotificationEventType] = [.received, .displayed, .suppressed, .opened, .dismissed]

    XCTAssertEqual(types.map(\.rawValue), ["received", "displayed", "suppressed", "opened", "dismissed"])
  }
}
