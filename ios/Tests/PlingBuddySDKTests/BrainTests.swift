import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

@MainActor
final class BrainTests: XCTestCase {
  func testCallsThatMetAnUnreadableStateAreReplayedInOrderOnceItCanBeRead() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let activity = Activity()
    let clock = FakeClock(start: Date(), activity: activity)
    let backend = FakeBackend(activity: activity)
    let platform = FakePlatform(given: nil, clock: clock, activity: activity)
    // identifierForVendor is nil until the first unlock after a reboot.
    var anchor: String?
    let queue = EventQueue(directory: directory.appendingPathComponent("events", isDirectory: true), clock: { clock.now })
    let store = StateStore(
      file: directory.appendingPathComponent("state.json"), queue: queue, readAnchor: { anchor }, reportStorageError: { _ in })
    let brain = Brain(
      store: store, queue: queue, platform: platform, client: BackendClient(transport: backend, clock: clock),
      reporter: ErrorReporter(post: { $0() }), clock: clock)

    brain.initialize(Configuration(applicationId: "app-1"), externalId: "user-1", recipientData: nil, deviceProperties: nil)
    brain.login("user-2", identityToken: nil)
    brain.setTags(["plan": "pro"])
    await settle(activity, clock)
    XCTAssertTrue(backend.requests.isEmpty, "nothing is sent while the state can't be read")

    anchor = "device-a"
    brain.protectedDataBecameAvailable()
    await settle(activity, clock)

    let puts = backend.requests.filter { $0.kind == "put" }
    XCTAssertEqual(puts.count, 1)
    XCTAssertEqual(puts.first?.body["external_id"] as? String, "user-2", "the login after the launch isn't lost")
    let recipient = puts.first?.body["recipient"] as? [String: Any]
    XCTAssertEqual((recipient?["tags"] as? [String: Any])?["plan"] as? String, "pro", "neither is the tag set for the new user")
  }

  func testAnInvalidInitializeLeavesTheStoredConfigurationAsItWas() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let activity = Activity()
    let clock = FakeClock(start: Date(), activity: activity)
    let queue = EventQueue(directory: directory.appendingPathComponent("events", isDirectory: true), clock: { clock.now })
    let store = StateStore(
      file: directory.appendingPathComponent("state.json"), queue: queue, readAnchor: { "device-a" }, reportStorageError: { _ in })
    let brain = Brain(
      store: store, queue: queue, platform: FakePlatform(given: nil, clock: clock, activity: activity),
      client: BackendClient(transport: FakeBackend(activity: activity), clock: clock), reporter: ErrorReporter(post: { $0() }), clock: clock)

    brain.initialize(Configuration(applicationId: "app-1", showNotificationsInForeground: true), externalId: nil, recipientData: nil, deviceProperties: nil)
    brain.initialize(Configuration(applicationId: " ", showNotificationsInForeground: nil), externalId: nil, recipientData: nil, deviceProperties: nil)

    // The delegate reads the foreground choice from the stored state.
    XCTAssertEqual(store.read { $0.showNotificationsInForeground }, true, "the ignored call changes nothing")
  }

  func testATokenAskedForBeforeTheScopeChangesIsNeverSentToTheNewScope() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let activity = Activity()
    let clock = FakeClock(start: Date(), activity: activity)
    let backend = FakeBackend(activity: activity)
    let queue = EventQueue(directory: directory.appendingPathComponent("events", isDirectory: true), clock: { clock.now })
    let store = StateStore(
      file: directory.appendingPathComponent("state.json"), queue: queue, readAnchor: { "device-a" }, reportStorageError: { _ in })
    let brain = Brain(
      store: store, queue: queue, platform: FakePlatform(given: nil, clock: clock, activity: activity),
      client: BackendClient(transport: backend, clock: clock), reporter: ErrorReporter(post: { $0() }), clock: clock)
    let lateToken = PendingToken()

    brain.initialize(
      Configuration(applicationId: "app-1", identityTokenProvider: { _ in await lateToken.wait() }), externalId: "user-1",
      recipientData: nil, deviceProperties: nil)
    await settle(activity, clock)
    // The provider is still getting app-1's token when the app moves to app-2, with the same user.
    brain.initialize(
      Configuration(applicationId: "app-2", identityTokenProvider: { _ in nil }), externalId: "user-1", recipientData: nil,
      deviceProperties: nil)
    lateToken.answer("token-for-app-1")
    await settle(activity, clock)

    let newScopePuts = backend.requests.filter { $0.kind == "put" && $0.body["application_id"] as? String == "app-2" }
    XCTAssertFalse(newScopePuts.isEmpty, "the new scope was synced")
    XCTAssertFalse(
      newScopePuts.contains { $0.headers.values.contains { $0.contains("token-for-app-1") } }, "app-1's token never goes to app-2")
  }

  func testALoginFromAnotherThreadWhileInitializeLoadsTheStateWaitsForItAndIsApplied() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("plingbuddy_tests.\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let activity = Activity()
    let clock = FakeClock(start: Date(), activity: activity)
    let queue = EventQueue(directory: directory.appendingPathComponent("events", isDirectory: true), clock: { clock.now })
    let loading = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let firstLoad = FirstTime()
    // The first load stops in the middle, as a slow disk would, until the other thread lets it go on.
    let store = StateStore(
      file: directory.appendingPathComponent("state.json"), queue: queue,
      readAnchor: {
        if firstLoad.take() {
          loading.signal()
          _ = release.wait(timeout: .now() + 5)
        }
        return "device-a"
      }, reportStorageError: { _ in })
    let brain = Brain(
      store: store, queue: queue, platform: FakePlatform(given: nil, clock: clock, activity: activity),
      client: BackendClient(transport: FakeBackend(activity: activity), clock: clock), reporter: ErrorReporter(post: { $0() }),
      clock: clock)
    let loginStarted = DispatchSemaphore(value: 0)
    let loggedIn = DispatchSemaphore(value: 0)
    let loginWaited = Flag()

    DispatchQueue.global().async {
      _ = loading.wait(timeout: .now() + 5)
      DispatchQueue.global().async {
        loginStarted.signal()
        brain.login("user-2", identityToken: nil)
        loggedIn.signal()
      }
      // The window starts when the login does, so a slow thread start can't pass for a wait on the lock.
      _ = loginStarted.wait(timeout: .now() + 5)
      if loggedIn.wait(timeout: .now() + 0.3) == .timedOut { loginWaited.set() } else { loggedIn.signal() }
      release.signal()
    }
    brain.initialize(Configuration(applicationId: "app-1"), externalId: nil, recipientData: nil, deviceProperties: nil)
    XCTAssertEqual(loggedIn.wait(timeout: .now() + 5), .success)

    XCTAssertTrue(loginWaited.isSet, "the login waits while initialize is still loading the state")
    XCTAssertEqual(store.read { $0.externalId }, "user-2", "and is applied once it's loaded, not lost")
  }

  private func settle(_ activity: Activity, _ clock: FakeClock) async {
    var quiet = 0
    while quiet < 60 {
      let before = activity.count
      _ = clock.wakeDue()
      await Task.yield()
      quiet = activity.count == before ? quiet + 1 : 0
    }
  }
}

/// A provider answer the test gives when it wants to.
@MainActor
private final class PendingToken {
  private var continuation: CheckedContinuation<String?, Never>?
  private var answered: String??

  func wait() async -> String? {
    if let answered { return answered }
    return await withCheckedContinuation { continuation = $0 }
  }

  func answer(_ token: String?) {
    answered = .some(token)
    continuation?.resume(returning: token)
    continuation = nil
  }
}

/// Answers true the first time it's asked, from any thread.
private final class FirstTime: @unchecked Sendable {
  private let lock = NSLock()
  private var taken = false

  func take() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if taken { return false }
    taken = true
    return true
  }
}

/// A flag one thread sets and another reads.
private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  var isSet: Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func set() {
    lock.lock()
    value = true
    lock.unlock()
  }
}
