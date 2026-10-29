import UserNotifications
import XCTest

@testable import PlingBuddySDK

@MainActor
final class IOSPlatformTests: XCTestCase {
  func testMapsEachAuthorizationStatus() {
    XCTAssertEqual(IOSPlatform.permissionStatus(.authorized), .granted)
    XCTAssertEqual(IOSPlatform.permissionStatus(.ephemeral), .granted)
    XCTAssertEqual(IOSPlatform.permissionStatus(.provisional), .provisional)
    XCTAssertEqual(IOSPlatform.permissionStatus(.denied), .denied)
    XCTAssertEqual(IOSPlatform.permissionStatus(.notDetermined), .notDetermined)
  }

  func testTheTokenIsLowercaseHex() {
    XCTAssertEqual(IOSPlatform.tokenString(from: Data([0x00, 0x0F, 0xA5, 0xFF])), "000fa5ff")
  }

  /// A provisioning profile as Xcode embeds it: binary signature data around the property list.
  private func profile(entitlements: [String: Any]) throws -> Data {
    let propertyList = try PropertyListSerialization.data(
      fromPropertyList: ["Name": "Test profile", "Entitlements": entitlements], format: .xml, options: 0)
    return Data([0x30, 0x82, 0x1f, 0x00, 0x06, 0x09]) + propertyList + Data([0xa0, 0x82, 0x00, 0xff])
  }

  func testReadsTheApnsEnvironmentFromTheProvisioningProfile() throws {
    XCTAssertEqual(IOSPlatform.apnsEnvironment(fromProvisioningProfile: try profile(entitlements: ["aps-environment": "development"])), "development")
    XCTAssertEqual(IOSPlatform.apnsEnvironment(fromProvisioningProfile: try profile(entitlements: ["aps-environment": "production"])), "production")
    // App Store and TestFlight builds embed none.
    XCTAssertEqual(IOSPlatform.apnsEnvironment(fromProvisioningProfile: nil), "production")
    XCTAssertEqual(IOSPlatform.apnsEnvironment(fromProvisioningProfile: Data([0x00]) + Data("<plist>not really".utf8)), "production")
    XCTAssertEqual(IOSPlatform.apnsEnvironment(fromProvisioningProfile: try profile(entitlements: ["get-task-allow": true])), "production")
  }

  func testSimulatorBuildsUseTheSandbox() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("Only simulator builds ignore the provisioning profile")
    #endif
    XCTAssertEqual(IOSPlatform(notificationCenter: FakeNotificationCenter(), registerForRemoteNotifications: {}).apnsEnvironment(), "sandbox")
  }

  func testConcurrentTokenRequestsShareOneRegistration() async {
    var registrations = 0
    let platform = IOSPlatform(notificationCenter: FakeNotificationCenter(), registerForRemoteNotifications: { registrations += 1 })

    let first = Task { @MainActor in await platform.pushToken() }
    let second = Task { @MainActor in await platform.pushToken() }
    for _ in 0..<10 { await Task.yield() }
    platform.completeTokenRequests(with: "000fa5ff")

    let firstToken = await first.value
    let secondToken = await second.value
    XCTAssertEqual(firstToken, "000fa5ff")
    XCTAssertEqual(secondToken, "000fa5ff")
    XCTAssertEqual(registrations, 1)
  }

  func testAskingPromptsWhileTheUserHasntAnsweredAndUpgradesProvisional() async {
    for status in [UNAuthorizationStatus.notDetermined, .provisional] {
      let center = FakeNotificationCenter()
      center.status = status

      let answer = await IOSPlatform(notificationCenter: center, registerForRemoteNotifications: {}).askForPermission(nil)

      XCTAssertEqual(answer, .granted)
      XCTAssertEqual(center.requestCount, 1)
    }
  }

  func testAskingWhenDeniedDoesntPromptAndAnswersDenied() async {
    let center = FakeNotificationCenter()
    center.status = .denied

    let answer = await IOSPlatform(notificationCenter: center, registerForRemoteNotifications: {}).askForPermission(nil)

    XCTAssertEqual(answer, .denied)
    XCTAssertEqual(center.requestCount, 0, "iOS won't prompt again; the Settings alert is offered instead")
  }

  func testAFailedPromptCountsAsNotGranted() async {
    let center = FakeNotificationCenter()
    center.requestError = NSError(domain: "test", code: 1)

    let answer = await IOSPlatform(notificationCenter: center, registerForRemoteNotifications: {}).askForPermission(nil)

    XCTAssertEqual(answer, .notDetermined)
  }
}

@MainActor
final class IOSPlatformRecoveryTests: XCTestCase {
  func testARegistrationApnsNeverAnsweredIsMadeAgainOnceItsStale() async {
    var registrations = 0
    var now = Date(timeIntervalSince1970: 1_790_000_000)
    let platform = IOSPlatform(notificationCenter: FakeNotificationCenter(), registerForRemoteNotifications: { registrations += 1 }, now: { now })

    let first = Task { @MainActor in await platform.pushToken() }
    for _ in 0..<10 { await Task.yield() }
    now = now.addingTimeInterval(16)
    let second = Task { @MainActor in await platform.pushToken() }
    for _ in 0..<10 { await Task.yield() }

    XCTAssertEqual(registrations, 2)
    platform.completeTokenRequests(with: "000fa5ff")
    let tokens = [await first.value, await second.value]
    XCTAssertEqual(tokens, ["000fa5ff", "000fa5ff"])
  }

  func testATokenRequestWhoseCallerGaveUpStopsWaiting() async {
    let platform = IOSPlatform(notificationCenter: FakeNotificationCenter(), registerForRemoteNotifications: {})

    let request = Task { @MainActor in await platform.pushToken() }
    for _ in 0..<10 { await Task.yield() }
    request.cancel()

    let token = await request.value
    XCTAssertNil(token)
  }

  func testAFailedPromptOrRegistrationIsReportedAsAPermissionError() async {
    var reported: [String] = []
    let center = FakeNotificationCenter()
    center.requestError = NSError(domain: "test", code: 1)
    let platform = IOSPlatform(notificationCenter: center, registerForRemoteNotifications: {}, reportPermissionError: { reported.append($0) })

    _ = await platform.askForPermission(nil)
    let request = Task { @MainActor in await platform.pushToken() }
    for _ in 0..<10 { await Task.yield() }
    platform.failTokenRequests(URLError(.notConnectedToInternet))

    let token = await request.value
    XCTAssertNil(token)
    XCTAssertEqual(reported.count, 2)
  }

  func testTheLaunchForegroundIsReportedBeforeStartingReturns() {
    var foregrounds = 0
    let platform = IOSPlatform(notificationCenter: FakeNotificationCenter(), registerForRemoteNotifications: {}, isInBackground: { false })

    platform.startLifecycle(onForeground: { foregrounds += 1 }, onBackground: {}, onEventsQueued: {})

    XCTAssertEqual(foregrounds, 1, "so the launch's check-in goes with the first sync, not a second PUT")
  }

  func testTheSettingsAlertAnswersHoweverItDisappears() {
    var answered = 0
    let alert = SettingsAlertController(title: "Off", message: nil, preferredStyle: .alert)
    alert.onDisappear = { answered += 1 }

    alert.viewDidDisappear(false)
    alert.viewDidDisappear(false)

    XCTAssertEqual(answered, 1)
  }

  func testATimeoutWhoseCallerIsCancelledAnswersNilWithoutWaitingForTheOperation() async {
    let caller = Task { @MainActor in
      await withTimeout(milliseconds: 60_000, clock: SystemClock()) { () -> String in
        // An operation that ignores cancellation, like an app's callback can.
        await withCheckedContinuation { continuation in
          DispatchQueue.main.asyncAfter(deadline: .now() + 30) { continuation.resume() }
        }
        return "late"
      }
    }
    for _ in 0..<10 { await Task.yield() }
    let started = Date()
    caller.cancel()

    let value = await caller.value
    XCTAssertNil(value)
    XCTAssertLessThan(Date().timeIntervalSince(started), 5)
  }
}
