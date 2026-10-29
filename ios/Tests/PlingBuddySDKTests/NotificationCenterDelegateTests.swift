import UserNotifications
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

// Tests for sharing iOS's one notification delegate slot: the SDK's wrapper,
// and the helpers for apps and wrappers with a delegate of their own.
// UNNotification can't be made in tests, so the logic runs on userInfo, with
// forwarding stubbed.
@MainActor
class NotificationCenterDelegateTests: XCTestCase {
  private var savedDelegate: NotificationCenterDelegate?
  private var savedEvents: AppNotificationEvents!
  private var directory: URL!
  private var queue: EventQueue!

  private let serviceNotification = NotificationSnapshot(
    userInfo: ["notification_id": "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"],
    requestIdentifier: "request",
    date: Date()
  )
  private let otherNotification = NotificationSnapshot(
    userInfo: ["aps": ["alert": "Hello"]],
    requestIdentifier: "other-request",
    date: Date()
  )

  override func setUp() async throws {
    // Tests start from no installed delegate.
    savedDelegate = NotificationCenterDelegate.installed
    savedEvents = AppNotificationEvents.shared
    NotificationCenterDelegate.installed = nil
    NotificationCenterDelegate.leavesAlone = { _ in false }
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    StoredForegroundChoice.use(nil, in: directory)
    queue = EventQueue(directory: directory)
    AppNotificationEvents.shared = AppNotificationEvents(
      queue: queue,
      readCredentials: { nil },
      reportedIds: ReportedNotificationIds(file: nil)
    )
  }

  override func tearDown() async throws {
    NotificationCenterDelegate.installed = savedDelegate
    NotificationCenterDelegate.leavesAlone = { _ in false }
    AppNotificationEvents.shared = savedEvents
    StoredForegroundChoice.restore()
    try? FileManager.default.removeItem(at: directory)
  }

  func testTheForegroundPresentationIsTheAppsStoredChoice() {
    // No file: before the first initialize, or before the first unlock.
    StoredForegroundChoice.use(nil, in: directory)
    XCTAssertEqual(ForegroundPresentation.options, [])
    StoredForegroundChoice.use(true, in: directory)
    XCTAssertEqual(ForegroundPresentation.options, [.banner, .list, .sound, .badge])
    StoredForegroundChoice.use(false, in: directory)
    XCTAssertEqual(ForegroundPresentation.options, [])
  }

  /// The `event_type`s queued so far, once the background work is done,
  /// sorted: events queued in the same millisecond have no order.
  private func queuedEventTypes() -> [String] {
    AppNotificationEvents.shared.waitForWork()
    return queue.pending().compactMap { $0.event["event_type"] as? String }.sorted()
  }

  // MARK: - Installing

  func testInstallsOnACenterWithoutADelegate() {
    let center = FakeDelegateHolder()

    XCTAssertTrue(NotificationCenterDelegate.installIfNeeded(on: center))

    XCTAssertTrue(center.delegate === NotificationCenterDelegate.installed)
    XCTAssertNil(NotificationCenterDelegate.installed?.previous)
  }

  func testKeepsTheDelegateThatWasThere() {
    let appDelegate = RecordingDelegate()
    let center = FakeDelegateHolder()
    center.delegate = appDelegate

    NotificationCenterDelegate.installIfNeeded(on: center)

    XCTAssertTrue(center.delegate is NotificationCenterDelegate)
    XCTAssertTrue(NotificationCenterDelegate.installed?.previous === appDelegate)
  }

  func testInstallsOncePerProcess() {
    NotificationCenterDelegate.installIfNeeded(on: FakeDelegateHolder())
    let secondCenter = FakeDelegateHolder()

    XCTAssertFalse(NotificationCenterDelegate.installIfNeeded(on: secondCenter))
    XCTAssertNil(secondCenter.delegate)
  }

  func testLeavesAloneADelegateAWrapperSaysPassesTheCallsOn() {
    let frameworkDelegate = RecordingDelegate()
    let center = FakeDelegateHolder()
    center.delegate = frameworkDelegate
    NotificationCenterDelegate.leavesAlone = { $0 === frameworkDelegate }

    XCTAssertFalse(NotificationCenterDelegate.installIfNeeded(on: center))
    XCTAssertTrue(center.delegate === frameworkDelegate)
  }

  // MARK: - willPresent

  func testHidesTheServicesNotificationsInTheForegroundByDefault() {
    let answers = willPresent(serviceNotification, forwardAnswer: [.banner])

    XCTAssertEqual(answers.options, [[]])
    XCTAssertEqual(answers.forwarded, 0)
    XCTAssertEqual(queuedEventTypes(), ["suppressed"])
  }

  func testShowsTheServicesNotificationsWhenTheAppChoseThat() {
    StoredForegroundChoice.use(true, in: directory)

    let answers = willPresent(serviceNotification, forwardAnswer: nil)

    XCTAssertEqual(answers.options, [[.banner, .list, .sound, .badge]])
    XCTAssertEqual(queuedEventTypes(), ["displayed"])
  }

  func testForwardsOtherNotificationsToThePreviousDelegate() {
    let answers = willPresent(otherNotification, forwardAnswer: [.banner])

    XCTAssertEqual(answers.forwarded, 1)
    XCTAssertEqual(answers.options, [[.banner]])
    XCTAssertEqual(queuedEventTypes(), [])
  }

  func testHidesOtherNotificationsWithoutAPreviousDelegate() {
    let answers = willPresent(otherNotification, forwardAnswer: nil)

    XCTAssertEqual(answers.options, [[]])
  }

  /// Calls the wrapper's `willPresent` for `notification`. The previous
  /// delegate answers `forwardAnswer`, or doesn't exist if it's nil.
  private func willPresent(
    _ notification: NotificationSnapshot,
    forwardAnswer: UNNotificationPresentationOptions?
  ) -> (options: [UNNotificationPresentationOptions], forwarded: Int) {
    var options: [UNNotificationPresentationOptions] = []
    var forwarded = 0
    NotificationCenterDelegate(previous: nil).willPresent(
      notification,
      forward: { handler in
        guard let forwardAnswer else { return false }
        forwarded += 1
        handler(forwardAnswer)
        return true
      },
      completionHandler: { options.append($0) }
    )
    return (options, forwarded)
  }

  // MARK: - didReceive

  func testReportsATapAndStillForwardsIt() {
    var completions = 0
    var forwarded = 0

    NotificationCenterDelegate(previous: nil).didReceive(
      serviceNotification,
      actionIdentifier: UNNotificationDefaultActionIdentifier,
      forward: { handler in
        forwarded += 1
        handler()
        return true
      },
      completionHandler: { completions += 1 }
    )

    XCTAssertEqual(forwarded, 1)
    XCTAssertEqual(completions, 1)
    XCTAssertEqual(queuedEventTypes(), ["displayed", "opened"])
  }

  func testCompletesAResponseWithoutAPreviousDelegate() {
    var completions = 0

    NotificationCenterDelegate(previous: nil).didReceive(
      otherNotification,
      actionIdentifier: UNNotificationDefaultActionIdentifier,
      forward: { _ in false },
      completionHandler: { completions += 1 }
    )

    XCTAssertEqual(completions, 1)
    XCTAssertEqual(queuedEventTypes(), [])
  }

  // MARK: - Helpers for apps with their own delegate

  func testHandleWillPresentAnswersOnlyForTheServicesNotifications() {
    StoredForegroundChoice.use(true, in: directory)
    var options: [UNNotificationPresentationOptions] = []

    XCTAssertFalse(PlingBuddy.handleWillPresent(otherNotification) { options.append($0) })
    XCTAssertTrue(PlingBuddy.handleWillPresent(serviceNotification) { options.append($0) })

    XCTAssertEqual(options, [[.banner, .list, .sound, .badge]])
    XCTAssertEqual(queuedEventTypes(), ["displayed"])
  }

  func testHandleDidReceiveCompletesOnlyForTheServicesNotifications() {
    var completions = 0

    let tap = UNNotificationDefaultActionIdentifier
    XCTAssertFalse(PlingBuddy.handleDidReceive(otherNotification, actionIdentifier: tap) { completions += 1 })
    XCTAssertTrue(PlingBuddy.handleDidReceive(serviceNotification, actionIdentifier: tap) { completions += 1 })

    XCTAssertEqual(completions, 1)
    XCTAssertEqual(queuedEventTypes(), ["displayed", "opened"])
  }

}

/// Stands in for `UNUserNotificationCenter`'s delegate slot.
private final class FakeDelegateHolder: NotificationDelegateHolding {
  weak var delegate: UNUserNotificationCenterDelegate?
}

/// A delegate the app set before the SDK installed its own.
private final class RecordingDelegate: NSObject, UNUserNotificationCenterDelegate {}
