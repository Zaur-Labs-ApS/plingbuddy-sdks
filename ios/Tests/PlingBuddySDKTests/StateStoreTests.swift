import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

final class StateStoreTests: XCTestCase {
  private var directory: URL!
  private var file: URL!
  private var queue: EventQueue!
  private var reported: [String] = []
  private var anchor: String? = "device-a"

  override func setUp() {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    file = directory.appendingPathComponent("plingbuddy_state", isDirectory: true).appendingPathComponent("state.json")
    queue = EventQueue(directory: directory.appendingPathComponent("events", isDirectory: true))
    reported = []
    anchor = "device-a"
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
  }

  private func store(fileToMove: URL? = nil) -> StateStore {
    StateStore(file: file, fileToMove: fileToMove, queue: queue, readAnchor: { [unowned self] in self.anchor }, reportStorageError: { [unowned self] in self.reported.append($0) })
  }

  /// A store with an accepted installation of user-1, a dirty email and one queued event of each kind.
  @discardableResult
  private func storedUserWithQueuedEvents() -> (installationId: String, secret: String) {
    let store = store()
    XCTAssertEqual(store.load(), .missing)
    let stored = store.updateInScope(applicationId: "application-id", baseUrl: "https://example.com/") { state -> (String, String) in
      state.logIn("user-1")
      state.setRecipientData(fields: ["email": "a@example.com"], metadata: nil, onlyChanged: false)
      state.accepted = AcceptedValues(
        externalId: "user-1", providerToken: nil, appVersion: "1.0", operatingSystemVersion: "17.5", environment: "production",
        deviceProperties: "{}", locale: [:])
      return (state.installationId, state.installationSecret)
    }!
    queue.add(endpoint: .devices, installationId: stored.0, event: ["event_type": "app_opened"])
    queue.add(endpoint: .devices, installationId: nil, event: ["event_type": "permission_granted"])
    return stored
  }

  func testARelaunchReadsBackEverythingThatWasStored() {
    let stored = storedUserWithQueuedEvents()

    let reloaded = store()
    XCTAssertEqual(reloaded.load(), .loaded)

    reloaded.read { state in
      XCTAssertEqual(state.installationId, stored.installationId)
      XCTAssertEqual(state.installationSecret, stored.secret)
      XCTAssertEqual(state.externalId, "user-1")
      XCTAssertEqual(state.record.fields["email"]?.value as? String, "a@example.com")
      XCTAssertTrue(state.record.isDirty)
      XCTAssertEqual(state.accepted?.appVersion, "1.0")
    }
  }

  func testTheDirectoryIsExcludedFromBackup() throws {
    storedUserWithQueuedEvents()

    let values = try file.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
    XCTAssertEqual(values.isExcludedFromBackup, true)
  }

  func testAFileThatCantBeReadYetIsLeftAlone() throws {
    storedUserWithQueuedEvents()
    let contents = try Data(contentsOf: file)
    // Stands in for protected data before the first unlock after a reboot.
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)

    XCTAssertEqual(store().load(), .unavailable)

    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    XCTAssertEqual(try Data(contentsOf: file), contents)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.appendingPathExtension("corrupt").path))
    XCTAssertEqual(queue.pending().count, 2, "neither the stamped nor the unstamped event is removed")
  }

  func testAnAnchorThatCantBeReadYetWaits() {
    storedUserWithQueuedEvents()
    anchor = nil

    XCTAssertEqual(store().load(), .unavailable)
    XCTAssertEqual(queue.pending().count, 2)
  }

  func testACorruptFileIsSetAsideAndTheQueueEmptied() throws {
    for contents in ["not json", #"{"version": 99}"#] {
      storedUserWithQueuedEvents()
      try contents.write(to: file, atomically: true, encoding: .utf8)
      reported = []

      XCTAssertEqual(store().load(), .missing)

      XCTAssertEqual(try String(contentsOf: file.appendingPathExtension("corrupt")), contents)
      XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
      XCTAssertTrue(queue.pending().isEmpty, "both the stamped and the unstamped event are removed")
      XCTAssertEqual(reported.count, 1)
    }
  }

  func testAnotherDevicesFileStartsANewInstallationThatKeepsTheUser() {
    let stored = storedUserWithQueuedEvents()
    anchor = "device-b"

    let store = store()
    XCTAssertEqual(store.load(), .loaded)

    store.read { state in
      XCTAssertNotEqual(state.installationId, stored.installationId)
      XCTAssertNotEqual(state.installationSecret, stored.secret)
      XCTAssertNil(state.accepted, "the new installation was never accepted")
      XCTAssertEqual(state.revision, 0)
      XCTAssertEqual(state.externalId, "user-1")
      XCTAssertEqual(state.record.fields["email"]?.value as? String, "a@example.com")
      XCTAssertTrue(state.record.isDirty)
      XCTAssertEqual(state.anchor, "device-b")
    }
    XCTAssertTrue(queue.pending().isEmpty, "both the stamped and the unstamped event are removed")
  }

  func testAStateFromBeforeTheAppGroupMovesIntoIt() throws {
    let support = directory.appendingPathComponent("support", isDirectory: true).appendingPathComponent("state.json")
    let old = StateStore(file: support, queue: queue, readAnchor: { "device-a" }, reportStorageError: { _ in })
    _ = old.load()
    let installationId = old.updateInScope(applicationId: "application-id", baseUrl: "https://example.com/") { $0.installationId }

    let moved = store(fileToMove: support)
    XCTAssertEqual(moved.load(), .loaded)

    XCTAssertEqual(moved.read { $0.installationId }, installationId)
    XCTAssertFalse(FileManager.default.fileExists(atPath: support.path))
  }

  func testEventsQueuedBeforeTheAppGroupMoveIntoItsQueue() throws {
    let supportEvents = directory.appendingPathComponent("support", isDirectory: true).appendingPathComponent("plingbuddy_events", isDirectory: true)
    let old = EventQueue(directory: supportEvents)
    old.add(endpoint: .devices, installationId: "installation-1", event: ["event_type": "app_opened"])
    old.add(endpoint: .notifications, installationId: "installation-1", event: ["event_type": "received"])

    let moved = StateStore(
      file: file, eventDirectoryToMove: supportEvents, queue: queue, readAnchor: { "device-a" }, reportStorageError: { _ in })
    _ = moved.load()

    XCTAssertEqual(queue.pending().map { $0.event["event_type"] as? String }.compactMap { $0 }.sorted(), ["app_opened", "received"])
    XCTAssertTrue(old.pending().isEmpty, "nothing is left where nothing reads it")
  }

  func testAnotherScopeStartsOverAndEmptiesTheQueue() {
    let stored = storedUserWithQueuedEvents()
    let store = store()
    _ = store.load()

    store.updateInScope(applicationId: "other-application", baseUrl: "https://example.com/") { _ in }

    store.read { state in
      XCTAssertNotEqual(state.installationId, stored.installationId)
      XCTAssertNil(state.externalId)
      XCTAssertTrue(state.record.entries.isEmpty)
      XCTAssertNil(state.accepted)
    }
    XCTAssertTrue(queue.pending().isEmpty)
  }

  func testReportersGetCredentialsOnlyForAnAcceptedInstallationWhoseRecipientIsntBeingDeleted() {
    let store = store()
    _ = store.load()
    store.updateInScope(applicationId: "application-id", baseUrl: "https://example.com/") { _ in }
    XCTAssertNil(EventCredentials.from(StateFile.read(file)))

    store.update { $0.accepted = AcceptedValues(externalId: nil, providerToken: nil, appVersion: "1.0", operatingSystemVersion: "17.5", environment: nil, deviceProperties: "{}", locale: [:]) }

    XCTAssertEqual(EventCredentials.from(StateFile.read(file))?.applicationId, "application-id")

    store.update { $0.deletion = PendingDeletion(externalId: nil) }

    XCTAssertNil(EventCredentials.from(StateFile.read(file)), "nothing may reach the backend under it after the delete")
  }

  func testCredentialsComeInTheBackendsFormat() {
    let secrets = (1...500).map { _ in Credentials.newInstallationSecret() }
    let ids = (1...500).map { _ in Credentials.newInstallationId() }
    let secretPattern = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]{43}$")
    let versionFour = try! NSRegularExpression(pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")

    XCTAssertTrue(secrets.allSatisfy { secretPattern.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil })
    XCTAssertEqual(Set(secrets).count, 500)
    XCTAssertTrue(ids.allSatisfy { versionFour.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil })
  }
}
