import UserNotifications
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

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
    queue().add(endpoint: .devices, installationId: "installation-id", event: deviceEvent("app_launched"))

    let event = queue().pending().first

    XCTAssertEqual(queue().pending().count, 1)
    XCTAssertEqual(event?.endpoint, .devices)
    XCTAssertEqual(event?.installationId, "installation-id")
    XCTAssertEqual(event?.event["event_type"] as? String, "app_launched")
    XCTAssertEqual(event?.event["occurred_at"] as? String, "2026-10-07T11:30:00.000+02:00")
  }

  func testPendingKeepsAMissingInstallation() {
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

    XCTAssertNil(queue().add(endpoint: .devices, installationId: nil, event: deviceEvent("app_launched")))
  }

  func testTheQueueDirectoryIsExcludedFromBackups() throws {
    queue().add(endpoint: .devices, installationId: nil, event: deviceEvent("app_launched"))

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
