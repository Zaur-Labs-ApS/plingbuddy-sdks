import UserNotifications
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

/// Stands in for `UNUserNotificationCenter`; the user "answers" with `grants`.
@MainActor
final class FakeNotificationCenter: NotificationAuthorizing {
  var status: UNAuthorizationStatus = .notDetermined
  var delivered: [NotificationSnapshot] = []
  var grants = true
  var requestError: Error?
  private(set) var requestCount = 0

  func authorizationStatus() async -> UNAuthorizationStatus {
    status
  }

  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
    requestCount += 1
    if let requestError {
      throw requestError
    }
    status = grants ? .authorized : .denied
    return grants
  }

  func deliveredNotificationSnapshots() async -> [NotificationSnapshot] {
    delivered
  }
}
