import Flutter
import UIKit
import XCTest


@testable import notification_backend

// Unit tests for the Swift side of the plugin. Permission prompts and APNs need a real
// device and user interaction, so these cover everything around them.
//
// Run from Xcode, or with `xcodebuild test` against `example/ios/Runner.xcworkspace`.

class RunnerTests: XCTestCase {

  // MARK: - Method calls

  func testUnknownMethodIsNotImplemented() {
    let plugin = NotificationBackendPlugin()
    let call = FlutterMethodCall(methodName: "getPlatformVersion", arguments: nil)

    let resultExpectation = expectation(description: "result block must be called")
    plugin.handle(call) { result in
      XCTAssertTrue(result as? NSObject === FlutterMethodNotImplemented)
      resultExpectation.fulfill()
    }
    waitForExpectations(timeout: 1)
  }

  func testGetOperatingSystemVersionReturnsTheShortSystemVersion() {
    let plugin = NotificationBackendPlugin()
    let call = FlutterMethodCall(methodName: "getOperatingSystemVersion", arguments: nil)

    let resultExpectation = expectation(description: "result block must be called")
    plugin.handle(call) { result in
      let version = result as? String
      XCTAssertEqual(version, UIDevice.current.systemVersion)
      // A dotted number such as "17.5", not a long description of the OS.
      XCTAssertNotNil(version?.range(of: #"^\d+(\.\d+)*$"#, options: .regularExpression))
      resultExpectation.fulfill()
    }
    waitForExpectations(timeout: 1)
  }

  // MARK: - Settings prompt

  func testSettingsPromptUsesDefaultsWithoutArguments() {
    let prompt = SettingsPrompt(arguments: nil)

    XCTAssertEqual(prompt.title, "Notifications are turned off")
    XCTAssertEqual(prompt.message, "To receive notifications, open Settings and allow notifications for this app.")
    XCTAssertEqual(prompt.openSettingsButton, "Open Settings")
    XCTAssertEqual(prompt.cancelButton, "Not now")
  }

  func testSettingsPromptUsesDefaultsForNullTexts() {
    // Dart sends every key, with null for texts the caller left out.
    let prompt = SettingsPrompt(arguments: [
      "settingsTitle": NSNull(),
      "settingsMessage": NSNull(),
      "settingsOpenButton": NSNull(),
      "settingsCancelButton": NSNull(),
    ])

    XCTAssertEqual(prompt.title, "Notifications are turned off")
    XCTAssertEqual(prompt.cancelButton, "Not now")
  }

  func testSettingsPromptUsesTheGivenTexts() {
    let prompt = SettingsPrompt(arguments: [
      "settingsTitle": "Notifikationer er slået fra",
      "settingsMessage": "Åbn indstillinger",
      "settingsOpenButton": "Åbn",
      "settingsCancelButton": "Ikke nu",
    ])

    XCTAssertEqual(prompt.title, "Notifikationer er slået fra")
    XCTAssertEqual(prompt.message, "Åbn indstillinger")
    XCTAssertEqual(prompt.openSettingsButton, "Åbn")
    XCTAssertEqual(prompt.cancelButton, "Ikke nu")
  }

  func testSettingsPromptMixesGivenTextsAndDefaults() {
    let prompt = SettingsPrompt(arguments: ["settingsTitle": "Custom title"])

    XCTAssertEqual(prompt.title, "Custom title")
    XCTAssertEqual(prompt.openSettingsButton, "Open Settings")
  }

  // MARK: - Device token

  func testTokenIsHexEncoded() {
    let deviceToken = Data([0x00, 0x0f, 0xa5, 0xff])

    XCTAssertEqual(NotificationBackendPlugin.tokenString(from: deviceToken), "000fa5ff")
  }

  func testTokenKeepsEveryByte() {
    let deviceToken = Data((0..<32).map { UInt8($0) })

    let token = NotificationBackendPlugin.tokenString(from: deviceToken)

    XCTAssertEqual(token.count, 64)
    XCTAssertTrue(token.hasPrefix("000102"))
  }

  func testRegistrationCallbacksWithoutPendingRequestsAreIgnored() {
    let plugin = NotificationBackendPlugin()

    // APNs can call back at any time, e.g. after the app registers on launch.
    plugin.application(UIApplication.shared, didRegisterForRemoteNotificationsWithDeviceToken: Data([0x01]))
    plugin.application(
      UIApplication.shared,
      didFailToRegisterForRemoteNotificationsWithError: NSError(domain: "test", code: 1)
    )
  }
}
