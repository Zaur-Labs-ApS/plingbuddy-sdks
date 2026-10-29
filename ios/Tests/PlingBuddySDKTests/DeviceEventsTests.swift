import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

final class DeviceEventsTests: XCTestCase {
  private var directory: URL!

  override func setUp() {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
  }

  func testAPermissionChangeThatCouldntBeQueuedIsReportedAtTheNextReading() throws {
    let queueDirectory = directory.appendingPathComponent("events", isDirectory: true)
    let queue = EventQueue(directory: queueDirectory)
    let store = StateStore(
      file: directory.appendingPathComponent("plingbuddy_state/state.json"), fileToMove: nil, queue: queue,
      readAnchor: { "device-a" }, reportStorageError: { _ in })
    _ = store.load()
    _ = store.updateInScope(applicationId: "application-id", baseUrl: "https://example.com/") { _ in true }
    let deviceEvents = DeviceEvents(store: store, queue: queue, clock: SteppedClock())
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("a file where the queue's directory should be".utf8).write(to: queueDirectory)

    deviceEvents.recordPermission(.granted)
    try FileManager.default.removeItem(at: queueDirectory)
    deviceEvents.recordPermission(.granted)

    XCTAssertEqual(queue.pending().map { $0.event["event_type"] as? String }, ["permission_granted"])
  }
}
