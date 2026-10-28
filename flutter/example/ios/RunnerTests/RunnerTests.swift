import Flutter
import UIKit
import UserNotifications
import XCTest

@testable import plingbuddy

// The plugin only translates between Flutter's channels and the SDK's bridge,
// so these tests run the real SDK behind it and check what comes out of the
// channels. The test host is the example app, which initializes the SDK at
// launch, so the tests don't depend on whether it is. Run from Xcode, or with
// `xcodebuild test` against `example/ios/Runner.xcworkspace`.

@MainActor
final class RunnerTests: XCTestCase {
  private var hostListening: [PlingBuddyPlugin] = []
  private var hostDelegateInstance: PlingBuddyPlugin?

  // The host app's own plugin listens and answers delegate calls; set it aside.
  override func setUp() async throws {
    hostListening = PlingBuddyPlugin.listening
    hostDelegateInstance = PlingBuddyPlugin.notificationDelegateInstance
    PlingBuddyPlugin.listening = []
  }

  override func tearDown() async throws {
    PlingBuddyPlugin.listening = hostListening
    PlingBuddyPlugin.giveListenerToOldest()
    PlingBuddyPlugin.notificationDelegateInstance = hostDelegateInstance
  }

  /// Listens like an engine's event channel and collects the `error` events
  /// the given tag key causes: invalid_argument, or not_initialized before initialize.
  private func listen(_ plugin: PlingBuddyPlugin, collecting events: @escaping () -> Void) {
    _ = plugin.onListen(withArguments: nil) { event in
      guard let event = event as? [String], event.count == 2, event[0] == "error",
        let payload = try? JSONSerialization.jsonObject(with: Data(event[1].utf8)) as? [String: Any],
        ["invalid_argument", "not_initialized"].contains(payload["code"] as? String)
      else { return }
      events()
    }
  }
  private func run(_ plugin: PlingBuddyPlugin, _ command: String, _ argumentsJson: String = "{}") async -> Any? {
    await withCheckedContinuation { continuation in
      plugin.handle(FlutterMethodCall(methodName: command, arguments: argumentsJson)) { continuation.resume(returning: $0) }
    }
  }

  func testACommandAnswersTheBridgesJsonOrItsErrorCode() async {
    let plugin = PlingBuddyPlugin()

    let status = await run(plugin, "permissionStatus")
    let unknown = await run(plugin, "noSuchCommand") as? FlutterError
    let malformed = await run(plugin, "login") as? FlutterError

    XCTAssertTrue(["\"granted\"", "\"provisional\"", "\"denied\"", "\"notDetermined\""].contains(status as? String))
    XCTAssertEqual(unknown?.code, "not_implemented")
    XCTAssertEqual(malformed?.code, "malformed_arguments")
  }

  func testTheBridgesEventsReachTheListenerAsNameAndPayload() async {
    let plugin = PlingBuddyPlugin()
    // The host app's own errors (it can't reach a backend) may arrive too, so
    // only the one this test causes counts.
    let received = expectation(description: "the error the blank tag key causes")
    received.assertForOverFulfill = false
    listen(plugin) { received.fulfill() }
    defer { _ = plugin.onCancel(withArguments: nil) }

    _ = await run(plugin, "setTags", #"{"tags": {"": "x"}}"#)

    await fulfillment(of: [received], timeout: 2)
  }

  func testTheFirstEngineToListenKeepsTheEventsUntilItStops() async {
    let uiEngine = PlingBuddyPlugin()
    let backgroundEngine = PlingBuddyPlugin()
    let uiReceived = expectation(description: "the UI engine gets the event")
    uiReceived.assertForOverFulfill = false
    let backgroundReceived = expectation(description: "the background engine gets the event once the UI engine stops")
    backgroundReceived.assertForOverFulfill = false
    var backgroundEventsWhileUIListened = 0
    var uiListening = true
    listen(uiEngine) { uiReceived.fulfill() }
    listen(backgroundEngine) {
      if uiListening { backgroundEventsWhileUIListened += 1 } else { backgroundReceived.fulfill() }
    }
    defer { _ = backgroundEngine.onCancel(withArguments: nil) }

    _ = await run(backgroundEngine, "setTags", #"{"tags": {"": "x"}}"#)
    await fulfillment(of: [uiReceived], timeout: 2)
    uiEngine.stopListening()
    uiListening = false
    _ = await run(backgroundEngine, "setTags", #"{"tags": {"": "x"}}"#)
    await fulfillment(of: [backgroundReceived], timeout: 2)

    XCTAssertEqual(backgroundEventsWhileUIListened, 0)
  }

  func testOnePluginAnswersCallsFlutterAppDelegatePassesOnAndAnotherTakesOverWhenItsEngineIsGone() {
    var first: PlingBuddyPlugin? = PlingBuddyPlugin()
    let second = PlingBuddyPlugin()
    PlingBuddyPlugin.notificationDelegateInstance = first

    XCTAssertTrue(first!.answersPassedOnCalls(delegate: FakeLifeCycleProvider()))
    XCTAssertFalse(second.answersPassedOnCalls(delegate: FakeLifeCycleProvider()))
    // Calls the SDK's own delegate forwarded on were answered already.
    XCTAssertFalse(first!.answersPassedOnCalls(delegate: OtherDelegate()))
    first = nil
    XCTAssertTrue(second.answersPassedOnCalls(delegate: FakeLifeCycleProvider()))
  }
}

/// Stands in for `FlutterAppDelegate` in the notification center's slot.
private final class FakeLifeCycleProvider: NSObject, FlutterAppLifeCycleProvider, UNUserNotificationCenterDelegate {
  func add(_ delegate: FlutterApplicationLifeCycleDelegate) {}
}

private final class OtherDelegate: NSObject, UNUserNotificationCenterDelegate {}
