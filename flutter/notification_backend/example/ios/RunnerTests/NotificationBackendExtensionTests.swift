import UserNotifications
import XCTest

@testable import notification_backend

// Tests for the code the app's Notification Service Extension links: the
// shared state store and the push helper. CocoaPods compiles it into the
// plugin too, which is how these tests reach it. Real App Groups need signed
// builds, so the store runs on a throwaway UserDefaults suite.

class NotificationBackendExtensionTests: XCTestCase {
  private var suiteName: String!
  private var defaults: UserDefaults!

  override func setUp() {
    suiteName = "notification_backend_tests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
    SharedStateStore.loggedUnavailableContainer = false
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
  }

  private let state = SharedState(
    applicationId: "application-id",
    baseUrl: "https://example.com/push/",
    subscriptionId: "subscription-id"
  )

  // MARK: - Shared state

  func testTheExtensionReadsWhatTheAppWrote() {
    let appStore = SharedStateStore(defaults: defaults)
    let extensionStore = SharedStateStore(defaults: UserDefaults(suiteName: suiteName)!)

    appStore.write(state)

    XCTAssertEqual(extensionStore.read(), state)
  }

  func testWritingAgainReplacesTheState() {
    let store = SharedStateStore(defaults: defaults)
    let moved = SharedState(applicationId: "application-id", baseUrl: "https://example.com/push/", subscriptionId: "other")

    store.write(state)
    store.write(moved)

    XCTAssertEqual(store.read(), moved)
  }

  func testWritingNilRemovesTheState() {
    let store = SharedStateStore(defaults: defaults)
    store.write(state)

    store.write(nil)

    XCTAssertNil(store.read())
    XCTAssertNil(defaults.object(forKey: SharedStateStore.stateKey))
  }

  func testReadsNothingBeforeTheAppWrote() {
    XCTAssertNil(SharedStateStore(defaults: defaults).read())
  }

  func testIgnoresIncompleteState() {
    defaults.set(["application_id": "application-id", "base_url": "https://example.com/"], forKey: SharedStateStore.stateKey)

    XCTAssertNil(SharedStateStore(defaults: defaults).read())
  }

  // MARK: - App Group

  func testNoAppGroupMeansNoStoreAndNoLog() {
    var messages: [String] = []

    for appGroup in [nil, "", "  "] {
      let store = SharedStateStore.forAppGroup(appGroup, containerURL: { _ in URL(fileURLWithPath: "/tmp") }) {
        messages.append($0)
      }
      XCTAssertNil(store)
    }
    // The app has no extension, which is fine.
    XCTAssertEqual(messages, [])
  }

  func testAnAppGroupThatCantBeOpenedIsLoggedOnce() {
    var messages: [String] = []
    var lookedUp: [String] = []

    for _ in 0..<2 {
      let store = SharedStateStore.forAppGroup(
        "group.example",
        containerURL: { lookedUp.append($0); return nil },
        log: { messages.append($0) }
      )
      XCTAssertNil(store)
    }

    XCTAssertEqual(lookedUp, ["group.example", "group.example"])
    XCTAssertEqual(messages.count, 1)
    XCTAssertTrue(messages[0].contains("group.example"))
  }

  func testAnAppGroupWithAContainerGivesAStore() {
    var messages: [String] = []

    let store = SharedStateStore.forAppGroup(suiteName, containerURL: { _ in URL(fileURLWithPath: "/tmp") }) {
      messages.append($0)
    }
    store?.write(state)

    XCTAssertEqual(SharedStateStore(defaults: defaults).read(), state)
    XCTAssertEqual(messages, [])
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

    XCTAssertEqual(NotificationBackendExtension.notificationId(from: userInfo), "a-notification-id")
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
      XCTAssertNil(NotificationBackendExtension.notificationId(from: userInfo), "\(userInfo)")
    }
  }

  func testShowsTheServicesPushUnchanged() {
    let helper = NotificationBackendExtension()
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
    let helper = NotificationBackendExtension()
    var deliveries = 0

    let handled = helper.didReceive(request(userInfo: ["aps": ["alert": "Hello"]])) { _ in deliveries += 1 }
    helper.serviceExtensionTimeWillExpire()

    XCTAssertFalse(handled)
    XCTAssertEqual(deliveries, 0)
  }

  func testDeliversOnceWhenTimeRunsOutAfterwards() {
    let helper = NotificationBackendExtension()
    var deliveries = 0

    _ = helper.didReceive(request(userInfo: ["notification_id": "a-notification-id"])) { _ in deliveries += 1 }
    helper.serviceExtensionTimeWillExpire()

    XCTAssertEqual(deliveries, 1)
  }
}
