import XCTest

@testable import PlingBuddyExtension

final class StateLocationTests: XCTestCase {
  private var directory: URL!

  override func setUp() {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
  }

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
}
