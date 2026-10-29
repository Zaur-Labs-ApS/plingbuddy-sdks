import UserNotifications
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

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
