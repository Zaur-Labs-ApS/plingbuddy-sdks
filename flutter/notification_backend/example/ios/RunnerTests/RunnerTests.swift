import Flutter
import UIKit
import UserNotifications
import XCTest


@testable import notification_backend

// Unit tests for the Swift side of the plugin. The notification center, the APNs
// registration and the alert presenter are faked, so these run without a device or
// user interaction; real prompts and APNs are left to the integration test.
//
// Run from Xcode, or with `xcodebuild test` against `example/ios/Runner.xcworkspace`.

@MainActor
class RunnerTests: XCTestCase {
  private var notificationCenter: FakeNotificationCenter!
  private var registrationCalls = 0
  /// What the fake APNs registration answers with right away; nil means it never answers.
  private var registrationAnswer: Data?
  private var presentingViewController: UIViewController?
  private var window: UIWindow?

  override func setUp() async throws {
    notificationCenter = FakeNotificationCenter()
    registrationCalls = 0
    registrationAnswer = nil
    presentingViewController = nil
  }

  override func tearDown() async throws {
    presentingViewController?.presentedViewController?.dismiss(animated: false)
    window?.isHidden = true
    window = nil
  }

  /// A plugin using the fakes above, timing out token requests after `timeout`.
  private func makePlugin(timeout: TimeInterval = 2) -> NotificationBackendPlugin {
    var plugin: NotificationBackendPlugin!
    plugin = NotificationBackendPlugin(
      notificationCenter: notificationCenter,
      registerForRemoteNotifications: { [unowned self] in
        registrationCalls += 1
        if let answer = registrationAnswer {
          plugin.application(UIApplication.shared, didRegisterForRemoteNotificationsWithDeviceToken: answer)
        }
      },
      tokenRequestTimeout: timeout,
      presenter: { [unowned self] in presentingViewController }
    )
    return plugin
  }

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

  // MARK: - getLocaleAndTimezone

  func testLocaleAndTimezoneTakesTheFirstPreferredLanguageAndTheRegion() {
    let values = NotificationBackendPlugin.localeAndTimezone(
      preferredLanguages: ["da-DK", "en-GB"],
      locale: Locale(identifier: "en_DK"),
      timeZone: TimeZone(identifier: "Europe/Copenhagen")!
    )

    XCTAssertEqual(values, ["language": "da-DK", "country": "DK", "timezone": "Europe/Copenhagen"])
  }

  func testLocaleAndTimezoneLeavesOutWhatIsMissing() {
    let values = NotificationBackendPlugin.localeAndTimezone(
      preferredLanguages: [],
      locale: Locale(identifier: "nb"),
      timeZone: TimeZone(identifier: "Europe/Oslo")!
    )

    XCTAssertEqual(values, ["timezone": "Europe/Oslo"])
  }

  func testGetLocaleAndTimezoneAnswersTheDevicesValues() {
    let plugin = NotificationBackendPlugin()
    let call = FlutterMethodCall(methodName: "getLocaleAndTimezone", arguments: nil)

    let resultExpectation = expectation(description: "result block must be called")
    plugin.handle(call) { result in
      let values = result as? [String: String]
      XCTAssertEqual(values?["timezone"], TimeZone.current.identifier)
      XCTAssertEqual(values?["language"], Locale.preferredLanguages.first)
      resultExpectation.fulfill()
    }
    waitForExpectations(timeout: 1)
  }

  // MARK: - Event queue

  /// Sends `method` with `arguments` to a plugin on a queue in `directory` and returns its answer.
  private func callEventQueue(_ method: String, _ arguments: [String: Any?]?, directory: URL) -> Any? {
    let plugin = NotificationBackendPlugin(eventQueue: { EventQueue(directory: directory) })
    var answer: Any?
    let resultExpectation = expectation(description: "result block must be called")
    plugin.handle(FlutterMethodCall(methodName: method, arguments: arguments as Any?)) { result in
      answer = result
      resultExpectation.fulfill()
    }
    waitForExpectations(timeout: 2)
    return answer
  }

  private func throwawayDirectory() -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("notification_backend_tests.\(UUID().uuidString)", isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    return directory
  }

  private let appOpened: [String: Any] = ["event_type": "app_opened", "occurred_at": "2026-10-07T11:30:00.000+02:00"]

  func testQueueEventAddsTheEventAndAnswersItsName() {
    let directory = throwawayDirectory()

    let name = callEventQueue(
      "queueEvent",
      ["endpoint": "devices", "subscriptionId": "subscription-id", "event": appOpened],
      directory: directory
    )

    let queued = EventQueue(directory: directory).pending()
    XCTAssertEqual(queued.count, 1)
    XCTAssertEqual(name as? String, queued.first?.name)
    XCTAssertEqual(queued.first?.endpoint, .devices)
    XCTAssertEqual(queued.first?.subscriptionId, "subscription-id")
  }

  func testQueueEventWithAnUnknownEndpointIsAnErrorAndQueuesNothing() {
    let directory = throwawayDirectory()

    let answer = callEventQueue("queueEvent", ["endpoint": "other", "event": appOpened], directory: directory)

    XCTAssertEqual((answer as? FlutterError)?.code, "invalid_arguments")
    XCTAssertTrue(EventQueue(directory: directory).pending().isEmpty)
  }

  func testQueueEventThatCantBeSavedIsAnError() {
    let directory = throwawayDirectory()

    let answer = callEventQueue(
      "queueEvent",
      ["endpoint": "devices", "event": ["value": Double.nan]],
      directory: directory
    )

    XCTAssertEqual((answer as? FlutterError)?.code, "failed")
  }

  func testEventQueueCallsWithoutADirectoryAreAnError() {
    let plugin = NotificationBackendPlugin(eventQueue: { nil })
    let resultExpectation = expectation(description: "result block must be called")

    plugin.handle(FlutterMethodCall(methodName: "pendingEvents", arguments: nil)) { result in
      XCTAssertEqual((result as? FlutterError)?.code, "unavailable")
      resultExpectation.fulfill()
    }

    waitForExpectations(timeout: 2)
  }

  func testPendingEventsAnswersTheQueuedEvents() {
    let directory = throwawayDirectory()
    let name = EventQueue(directory: directory).add(endpoint: .notifications, subscriptionId: nil, event: appOpened)

    let answer = callEventQueue("pendingEvents", nil, directory: directory) as? [[String: Any]]

    XCTAssertEqual(answer?.count, 1)
    XCTAssertEqual(answer?.first?["name"] as? String, name)
    XCTAssertEqual(answer?.first?["endpoint"] as? String, "notifications")
    XCTAssertTrue(answer?.first?["subscriptionId"] is NSNull)
    XCTAssertEqual((answer?.first?["event"] as? [String: Any])?["event_type"] as? String, "app_opened")
  }

  func testRemoveEventsDeletesTheNamedEvents() {
    let directory = throwawayDirectory()
    let queue = EventQueue(directory: directory)
    let sent = queue.add(endpoint: .devices, subscriptionId: "subscription-id", event: appOpened)!
    let waiting = queue.add(endpoint: .devices, subscriptionId: "subscription-id", event: appOpened)!

    let answer = callEventQueue("removeEvents", ["names": [sent]], directory: directory)

    XCTAssertNil(answer)
    XCTAssertEqual(queue.pending().map(\.name), [waiting])
  }

  func testRegisterConnectsTheChannelAndTheApplicationDelegate() {
    let registrar = FakeRegistrar()

    NotificationBackendPlugin.register(with: registrar)

    XCTAssertEqual(registrar.methodCallDelegates.count, 1)
    XCTAssertTrue(registrar.methodCallDelegates.first is NotificationBackendPlugin)
    // Without it, the didRegisterForRemoteNotifications callbacks never arrive.
    XCTAssertTrue(registrar.applicationDelegates.first === registrar.methodCallDelegates.first)
  }

  // MARK: - State shared with the extension

  /// Sends `shareState` with `arguments` to `plugin` and returns its answer.
  @discardableResult
  private func shareState(_ arguments: [String: Any?]?, plugin: NotificationBackendPlugin) -> Any? {
    let call = FlutterMethodCall(methodName: "shareState", arguments: arguments as Any?)

    var answer: Any?
    let resultExpectation = expectation(description: "result block must be called")
    plugin.handle(call) { result in
      answer = result
      resultExpectation.fulfill()
    }
    waitForExpectations(timeout: 1)
    return answer
  }

  /// `shareState(_:plugin:)` on a new plugin on `store`, expecting success.
  private func shareState(_ arguments: [String: Any?]?, store: SharedStateStore?) {
    XCTAssertNil(shareState(arguments, plugin: NotificationBackendPlugin(sharedStateStore: { store })))
  }

  private let validArguments: [String: Any?] = [
    "applicationId": "application-id", "baseUrl": "https://example.com/", "subscriptionId": "subscription-id",
  ]

  private func makeSuite() -> (UserDefaults, SharedStateStore) {
    let suiteName = "notification_backend_tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
    return (defaults, SharedStateStore(defaults: defaults))
  }

  func testShareStateStoresTheIdsForTheExtension() {
    let (defaults, store) = makeSuite()

    shareState(validArguments, store: store)

    let extensionStore = SharedStateStore(defaults: defaults)
    XCTAssertEqual(
      extensionStore.read(),
      SharedState(applicationId: "application-id", baseUrl: "https://example.com/", subscriptionId: "subscription-id")
    )
  }

  func testShareStateWithoutASubscriptionRemovesTheIds() {
    let (_, store) = makeSuite()
    store.write(SharedState(applicationId: "application-id", baseUrl: "https://example.com/", subscriptionId: "old"))

    // Dart sends null, which arrives as NSNull.
    shareState(["applicationId": "application-id", "baseUrl": "https://example.com/", "subscriptionId": NSNull()], store: store)

    XCTAssertNil(store.read())
  }

  func testShareStateWithoutTheIdsIsAnErrorAndChangesNothing() {
    let (_, store) = makeSuite()
    let state = SharedState(applicationId: "application-id", baseUrl: "https://example.com/", subscriptionId: "kept")
    store.write(state)
    let plugin = NotificationBackendPlugin(sharedStateStore: { store })

    for arguments in [nil, ["applicationId": "application-id", "subscriptionId": "new"]] as [[String: Any?]?] {
      // An error, so Dart doesn't count the state as shared and sends it again.
      let answer = shareState(arguments, plugin: plugin) as? FlutterError
      XCTAssertEqual(answer?.code, "invalid_arguments")
    }

    XCTAssertEqual(store.read(), state)
  }

  func testShareStateWithoutAnAppGroupSucceeds() {
    shareState(validArguments, store: nil)
  }

  func testTheStoreIsCreatedOnTheFirstShareStateOnly() {
    let (_, store) = makeSuite()
    var created = 0
    let plugin = NotificationBackendPlugin(sharedStateStore: {
      created += 1
      return store
    })
    // Launch doesn't wait for the App Group lookup.
    XCTAssertEqual(created, 0)

    shareState(validArguments, plugin: plugin)
    shareState(validArguments, plugin: plugin)

    XCTAssertEqual(created, 1)
  }

  // MARK: - APNs environment

  /// A provisioning profile as Xcode embeds it: binary signature data around
  /// the property list.
  private func profile(entitlements: [String: Any]) throws -> Data {
    let propertyList = try PropertyListSerialization.data(
      fromPropertyList: ["Name": "Test profile", "Entitlements": entitlements],
      format: .xml,
      options: 0
    )
    return Data([0x30, 0x82, 0x1f, 0x00, 0x06, 0x09]) + propertyList + Data([0xa0, 0x82, 0x00, 0xff])
  }

  func testReadsTheDevelopmentEnvironment() throws {
    let data = try profile(entitlements: ["aps-environment": "development"])

    XCTAssertEqual(NotificationBackendPlugin.apnsEnvironment(fromProvisioningProfile: data), "development")
  }

  func testReadsTheProductionEnvironment() throws {
    let data = try profile(entitlements: ["aps-environment": "production"])

    XCTAssertEqual(NotificationBackendPlugin.apnsEnvironment(fromProvisioningProfile: data), "production")
  }

  func testAssumesProductionWithoutAProfile() {
    // App Store and TestFlight builds don't embed one.
    XCTAssertEqual(NotificationBackendPlugin.apnsEnvironment(fromProvisioningProfile: nil), "production")
  }

  func testAssumesProductionForAnUnreadableProfile() {
    let garbage = Data([0x00, 0x01, 0x02]) + Data("<plist>not really".utf8)

    XCTAssertEqual(NotificationBackendPlugin.apnsEnvironment(fromProvisioningProfile: garbage), "production")
  }

  func testAssumesProductionWithoutThePushEntitlement() throws {
    let data = try profile(entitlements: ["get-task-allow": true])

    XCTAssertEqual(NotificationBackendPlugin.apnsEnvironment(fromProvisioningProfile: data), "production")
  }

  func testSimulatorBuildsUseTheDevelopmentEnvironment() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("Only simulator builds ignore the provisioning profile")
    #endif
    let productionProfile = try profile(entitlements: ["aps-environment": "production"])
    let plugin = NotificationBackendPlugin(provisioningProfile: { productionProfile })
    let call = FlutterMethodCall(methodName: "getApnsEnvironment", arguments: nil)

    let resultExpectation = expectation(description: "result block must be called")
    plugin.handle(call) { result in
      XCTAssertEqual(result as? String, "development")
      resultExpectation.fulfill()
    }
    waitForExpectations(timeout: 1)
  }

  // MARK: - Authorization

  func testAsksWhenNotDeterminedAndReturnsTheToken() async {
    notificationCenter.status = .notDetermined
    registrationAnswer = Data([0xab, 0xcd])

    let token = await makePlugin().askForPermission(settingsPrompt: SettingsPrompt(arguments: nil))

    XCTAssertEqual(notificationCenter.requestCount, 1)
    XCTAssertEqual(token, "abcd")
  }

  func testAsksForFullAuthorizationWhenProvisional() async {
    notificationCenter.status = .provisional
    registrationAnswer = Data([0x01])

    let token = await makePlugin().askForPermission(settingsPrompt: SettingsPrompt(arguments: nil))

    XCTAssertEqual(notificationCenter.requestCount, 1)
    XCTAssertEqual(token, "01")
  }

  func testGetTokenNeverAsksAndAcceptsProvisional() async {
    notificationCenter.status = .provisional
    registrationAnswer = Data([0x01])

    let token = await makePlugin().getToken()

    XCTAssertEqual(notificationCenter.requestCount, 0)
    XCTAssertEqual(token, "01")
  }

  func testGetTokenIsNilWithoutAuthorization() async {
    notificationCenter.status = .notDetermined

    let token = await makePlugin().getToken()

    XCTAssertNil(token)
    XCTAssertEqual(registrationCalls, 0)
  }

  func testReturnsNilWhenTheUserDeclines() async {
    notificationCenter.status = .notDetermined
    notificationCenter.grants = false

    let token = await makePlugin().askForPermission(settingsPrompt: SettingsPrompt(arguments: nil))

    XCTAssertNil(token)
    XCTAssertEqual(registrationCalls, 0)
  }

  func testReturnsNilWhenRequestingAuthorizationFails() async {
    notificationCenter.status = .notDetermined
    notificationCenter.requestError = NSError(domain: "test", code: 1)

    let token = await makePlugin().askForPermission(settingsPrompt: SettingsPrompt(arguments: nil))

    XCTAssertNil(token)
    XCTAssertEqual(registrationCalls, 0)
  }

  // MARK: - Settings prompt

  func testSettingsPromptReturnsRightAwayWithoutAViewController() async {
    notificationCenter.status = .denied

    let token = await makePlugin().askForPermission(settingsPrompt: SettingsPrompt(arguments: nil))

    XCTAssertNil(token)
  }

  func testSettingsPromptReturnsRightAwayWhenTheViewControllerIsNotInAWindow() async {
    notificationCenter.status = .denied
    presentingViewController = UIViewController()

    let token = await makePlugin().askForPermission(settingsPrompt: SettingsPrompt(arguments: nil))

    XCTAssertNil(token)
    XCTAssertNil(presentingViewController?.presentedViewController)
  }

  func testConcurrentSettingsPromptsShareOneAlert() async throws {
    notificationCenter.status = .denied
    let presenter = try showViewControllerInAWindow()
    let plugin = makePlugin()

    let first = Task { await plugin.askForPermission(settingsPrompt: SettingsPrompt(arguments: nil)) }
    await waitUntil { presenter.presentedViewController is UIAlertController }
    let alert = presenter.presentedViewController
    let second = Task { await plugin.askForPermission(settingsPrompt: SettingsPrompt(arguments: nil)) }
    await settle()

    XCTAssertTrue(presenter.presentedViewController === alert)
    plugin.completeSettingsPrompts()
    let firstToken = await first.value
    let secondToken = await second.value
    XCTAssertNil(firstToken)
    XCTAssertNil(secondToken)
  }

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

  func testTokenRequestGivesUpAfterTheTimeout() async {
    notificationCenter.status = .authorized

    let token = await makePlugin(timeout: 0.05).getToken()

    XCTAssertNil(token)
    XCTAssertEqual(registrationCalls, 1)
  }

  func testConcurrentTokenRequestsShareOneRegistration() async {
    notificationCenter.status = .authorized
    let plugin = makePlugin()

    let first = Task { await plugin.getToken() }
    let second = Task { await plugin.getToken() }
    await settle()
    plugin.application(UIApplication.shared, didRegisterForRemoteNotificationsWithDeviceToken: Data([0x42]))

    let firstToken = await first.value
    let secondToken = await second.value
    XCTAssertEqual(firstToken, "42")
    XCTAssertEqual(secondToken, "42")
    XCTAssertEqual(registrationCalls, 1)
  }

  func testATokenArrivingAfterTheTimeoutIsNotDeliveredTwice() async {
    notificationCenter.status = .authorized
    let plugin = makePlugin(timeout: 0.05)

    let timedOut = await plugin.getToken()
    // A second resume of the same continuation would crash the test.
    plugin.application(UIApplication.shared, didRegisterForRemoteNotificationsWithDeviceToken: Data([0x01]))
    try? await Task.sleep(nanoseconds: 100_000_000)

    XCTAssertNil(timedOut)
  }

  func testAnAnswerBeforeTheTimeoutIsNotFollowedByTheTimeout() async {
    notificationCenter.status = .authorized
    registrationAnswer = Data([0x07])
    let plugin = makePlugin(timeout: 0.05)

    let token = await plugin.getToken()
    // The timeout fires after this and must find nothing left to resume.
    try? await Task.sleep(nanoseconds: 100_000_000)

    XCTAssertEqual(token, "07")
  }

  func testRegistrationCallbacksWithoutPendingRequestsAreIgnored() async {
    notificationCenter.status = .authorized
    let plugin = makePlugin()

    // APNs can call back at any time, e.g. after the app registers on launch.
    plugin.application(UIApplication.shared, didRegisterForRemoteNotificationsWithDeviceToken: Data([0x01]))
    plugin.application(
      UIApplication.shared,
      didFailToRegisterForRemoteNotificationsWithError: NSError(domain: "test", code: 1)
    )

    // Neither answer was kept for a later request, which waits for its own.
    let later = Task { await plugin.getToken() }
    await settle()
    plugin.application(UIApplication.shared, didRegisterForRemoteNotificationsWithDeviceToken: Data([0x02]))
    let token = await later.value
    XCTAssertEqual(token, "02")
  }

  func testFailedRegistrationReturnsNil() async {
    notificationCenter.status = .authorized
    let plugin = makePlugin()

    let request = Task { await plugin.getToken() }
    await settle()
    plugin.application(
      UIApplication.shared,
      didFailToRegisterForRemoteNotificationsWithError: NSError(domain: "test", code: 1)
    )

    let token = await request.value
    XCTAssertNil(token)
  }

  // MARK: - Helpers

  /// Gives tasks started by the test a chance to run up to their next suspension.
  private func settle() async {
    for _ in 0..<10 {
      await Task.yield()
    }
  }

  private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  private func showViewControllerInAWindow() throws -> UIViewController {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    let viewController = UIViewController()
    window.rootViewController = viewController
    window.makeKeyAndVisible()
    self.window = window
    presentingViewController = viewController
    return viewController
  }
}

/// Stands in for `UNUserNotificationCenter`; the user "answers" with `grants`.
@MainActor
private final class FakeNotificationCenter: NotificationAuthorizing {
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

/// A texture registry that registers nothing; the plugin has no textures.
private final class FakeTextureRegistry: NSObject, FlutterTextureRegistry {
  func register(_ texture: FlutterTexture) -> Int64 { 0 }

  func textureFrameAvailable(_ textureId: Int64) {}

  func unregisterTexture(_ textureId: Int64) {}
}

/// Records what a plugin registers. The messenger comes from an engine that
/// is never run.
private final class FakeRegistrar: NSObject, FlutterPluginRegistrar {
  private let engine = FlutterEngine(name: "registrar-test")
  private let textureRegistry = FakeTextureRegistry()
  private(set) var methodCallDelegates: [NSObject] = []
  private(set) var applicationDelegates: [NSObject] = []

  var viewController: UIViewController? { nil }

  func messenger() -> FlutterBinaryMessenger { engine.binaryMessenger }

  func textures() -> FlutterTextureRegistry { textureRegistry }

  func register(_ factory: FlutterPlatformViewFactory, withId factoryId: String) {}

  func register(
    _ factory: FlutterPlatformViewFactory,
    withId factoryId: String,
    gestureRecognizersBlockingPolicy: FlutterPlatformViewGestureRecognizersBlockingPolicy
  ) {}

  func publish(_ value: NSObject) {}

  func addMethodCallDelegate(_ delegate: FlutterPlugin & NSObjectProtocol, channel: FlutterMethodChannel) {
    methodCallDelegates.append(delegate as! NSObject)
  }

  func addApplicationDelegate(_ delegate: FlutterPlugin & NSObjectProtocol) {
    applicationDelegates.append(delegate as! NSObject)
  }

  func addSceneDelegate(_ delegate: FlutterSceneLifeCycleDelegate & NSObjectProtocol) {}

  func lookupKey(forAsset asset: String) -> String { asset }

  func lookupKey(forAsset asset: String, fromPackage package: String) -> String { asset }
}

// Tests for reading the notification permission without prompting.
@MainActor
class PermissionStatusTests: XCTestCase {
  func testMapsEachAuthorizationStatusToDartsNames() {
    XCTAssertEqual(NotificationBackendPlugin.permissionStatus(.authorized), "granted")
    XCTAssertEqual(NotificationBackendPlugin.permissionStatus(.ephemeral), "granted")
    XCTAssertEqual(NotificationBackendPlugin.permissionStatus(.provisional), "provisional")
    XCTAssertEqual(NotificationBackendPlugin.permissionStatus(.denied), "denied")
    XCTAssertEqual(NotificationBackendPlugin.permissionStatus(.notDetermined), "notDetermined")
  }

  func testTheChannelMethodReadsTheNotificationCenterWithoutPrompting() async {
    let center = FakeNotificationCenter()
    center.status = .provisional
    let plugin = NotificationBackendPlugin(notificationCenter: center)

    let answer = await withCheckedContinuation { continuation in
      plugin.handle(FlutterMethodCall(methodName: "getPermissionStatus", arguments: nil)) { continuation.resume(returning: $0) }
    }

    XCTAssertEqual(answer as? String, "provisional")
    XCTAssertEqual(center.requestCount, 0)
  }
}

// Tests for sharing iOS's one notification delegate slot: the SDK's wrapper,
// FlutterAppDelegate passing calls on to plugins, and the helpers for apps with
// a delegate of their own. UNNotification can't be made in tests, so the logic
// runs on userInfo, with forwarding stubbed.
@MainActor
class NotificationCenterDelegateTests: XCTestCase {
  private var savedDelegate: NotificationCenterDelegate?
  private var savedInstance: NotificationBackendPlugin?
  private var savedEvents: AppNotificationEvents!
  private var directory: URL!
  private var queue: EventQueue!

  private let serviceNotification = NotificationSnapshot(
    userInfo: ["notification_id": "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"],
    requestIdentifier: "request",
    date: Date()
  )
  private let otherNotification = NotificationSnapshot(
    userInfo: ["aps": ["alert": "Hello"]],
    requestIdentifier: "other-request",
    date: Date()
  )

  override func setUp() async throws {
    // The host app's plugin installed the real one; tests start from none.
    savedDelegate = NotificationCenterDelegate.installed
    savedInstance = NotificationBackendPlugin.notificationDelegateInstance
    savedEvents = AppNotificationEvents.shared
    NotificationCenterDelegate.installed = nil
    NotificationBackendPlugin.notificationDelegateInstance = nil
    ForegroundPresentation.showInForeground = nil
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("notification_backend_tests.\(UUID().uuidString)", isDirectory: true)
    queue = EventQueue(directory: directory)
    AppNotificationEvents.shared = AppNotificationEvents(
      queue: queue,
      sharedStateStore: nil,
      reportedIds: ReportedNotificationIds(file: nil)
    )
  }

  override func tearDown() async throws {
    NotificationCenterDelegate.installed = savedDelegate
    NotificationBackendPlugin.notificationDelegateInstance = savedInstance
    AppNotificationEvents.shared = savedEvents
    ForegroundPresentation.showInForeground = nil
    try? FileManager.default.removeItem(at: directory)
  }

  /// The `event_type`s queued so far, once the background work is done,
  /// sorted: events queued in the same millisecond have no order.
  private func queuedEventTypes() -> [String] {
    AppNotificationEvents.shared.waitForWork()
    return queue.pending().compactMap { $0.event["event_type"] as? String }.sorted()
  }

  // MARK: - Installing

  func testInstallsOnACenterWithoutADelegate() {
    let center = FakeDelegateHolder()

    XCTAssertTrue(NotificationCenterDelegate.installIfNeeded(on: center))

    XCTAssertTrue(center.delegate === NotificationCenterDelegate.installed)
    XCTAssertNil(NotificationCenterDelegate.installed?.previous)
  }

  func testKeepsTheDelegateThatWasThere() {
    let appDelegate = RecordingDelegate()
    let center = FakeDelegateHolder()
    center.delegate = appDelegate

    NotificationCenterDelegate.installIfNeeded(on: center)

    XCTAssertTrue(center.delegate is NotificationCenterDelegate)
    XCTAssertTrue(NotificationCenterDelegate.installed?.previous === appDelegate)
  }

  func testInstallsOncePerProcess() {
    NotificationCenterDelegate.installIfNeeded(on: FakeDelegateHolder())
    let secondCenter = FakeDelegateHolder()

    XCTAssertFalse(NotificationCenterDelegate.installIfNeeded(on: secondCenter))
    XCTAssertNil(secondCenter.delegate)
  }

  func testDoesntWrapFlutterAppDelegate() {
    let flutterAppDelegate = FakeLifeCycleProvider()
    let center = FakeDelegateHolder()
    center.delegate = flutterAppDelegate

    XCTAssertFalse(NotificationCenterDelegate.installIfNeeded(on: center))
    XCTAssertTrue(center.delegate === flutterAppDelegate)
  }

  func testRegisteringInstallsTheDelegate() {
    let center = FakeDelegateHolder()

    NotificationBackendPlugin.register(NotificationBackendPlugin(), with: FakeRegistrar(), notificationCenter: center)

    XCTAssertTrue(center.delegate is NotificationCenterDelegate)
  }

  // MARK: - willPresent

  func testHidesTheServicesNotificationsInTheForegroundByDefault() {
    let answers = willPresent(serviceNotification, forwardAnswer: [.banner])

    XCTAssertEqual(answers.options, [[]])
    XCTAssertEqual(answers.forwarded, 0)
    XCTAssertEqual(queuedEventTypes(), ["suppressed"])
  }

  func testShowsTheServicesNotificationsWhenTheAppChoseThat() {
    ForegroundPresentation.showInForeground = true

    let answers = willPresent(serviceNotification, forwardAnswer: nil)

    XCTAssertEqual(answers.options, [[.banner, .list, .sound, .badge]])
    XCTAssertEqual(queuedEventTypes(), ["displayed"])
  }

  func testForwardsOtherNotificationsToThePreviousDelegate() {
    let answers = willPresent(otherNotification, forwardAnswer: [.banner])

    XCTAssertEqual(answers.forwarded, 1)
    XCTAssertEqual(answers.options, [[.banner]])
    XCTAssertEqual(queuedEventTypes(), [])
  }

  func testHidesOtherNotificationsWithoutAPreviousDelegate() {
    let answers = willPresent(otherNotification, forwardAnswer: nil)

    XCTAssertEqual(answers.options, [[]])
  }

  /// Calls the wrapper's `willPresent` for `notification`. The previous
  /// delegate answers `forwardAnswer`, or doesn't exist if it's nil.
  private func willPresent(
    _ notification: NotificationSnapshot,
    forwardAnswer: UNNotificationPresentationOptions?
  ) -> (options: [UNNotificationPresentationOptions], forwarded: Int) {
    var options: [UNNotificationPresentationOptions] = []
    var forwarded = 0
    NotificationCenterDelegate(previous: nil).willPresent(
      notification,
      forward: { handler in
        guard let forwardAnswer else { return false }
        forwarded += 1
        handler(forwardAnswer)
        return true
      },
      completionHandler: { options.append($0) }
    )
    return (options, forwarded)
  }

  // MARK: - didReceive

  func testReportsATapAndStillForwardsIt() {
    var completions = 0
    var forwarded = 0

    NotificationCenterDelegate(previous: nil).didReceive(
      serviceNotification,
      actionIdentifier: UNNotificationDefaultActionIdentifier,
      forward: { handler in
        forwarded += 1
        handler()
        return true
      },
      completionHandler: { completions += 1 }
    )

    XCTAssertEqual(forwarded, 1)
    XCTAssertEqual(completions, 1)
    XCTAssertEqual(queuedEventTypes(), ["displayed", "opened"])
  }

  func testCompletesAResponseWithoutAPreviousDelegate() {
    var completions = 0

    NotificationCenterDelegate(previous: nil).didReceive(
      otherNotification,
      actionIdentifier: UNNotificationDefaultActionIdentifier,
      forward: { _ in false },
      completionHandler: { completions += 1 }
    )

    XCTAssertEqual(completions, 1)
    XCTAssertEqual(queuedEventTypes(), [])
  }

  // MARK: - Helpers for apps with their own delegate

  func testHandleWillPresentAnswersOnlyForTheServicesNotifications() {
    ForegroundPresentation.showInForeground = true
    var options: [UNNotificationPresentationOptions] = []

    XCTAssertFalse(NotificationBackendPlugin.handleWillPresent(otherNotification) { options.append($0) })
    XCTAssertTrue(NotificationBackendPlugin.handleWillPresent(serviceNotification) { options.append($0) })

    XCTAssertEqual(options, [[.banner, .list, .sound, .badge]])
    XCTAssertEqual(queuedEventTypes(), ["displayed"])
  }

  func testHandleDidReceiveCompletesOnlyForTheServicesNotifications() {
    var completions = 0

    let tap = UNNotificationDefaultActionIdentifier
    XCTAssertFalse(NotificationBackendPlugin.handleDidReceive(otherNotification, actionIdentifier: tap) { completions += 1 })
    XCTAssertTrue(NotificationBackendPlugin.handleDidReceive(serviceNotification, actionIdentifier: tap) { completions += 1 })

    XCTAssertEqual(completions, 1)
    XCTAssertEqual(queuedEventTypes(), ["displayed", "opened"])
  }

  // MARK: - Calls FlutterAppDelegate passes on

  func testOnlyTheFirstInstanceAnswersWhileFlutterAppDelegateIsTheDelegate() {
    let first = NotificationBackendPlugin()
    let second = NotificationBackendPlugin()
    NotificationBackendPlugin.register(first, with: FakeRegistrar(), notificationCenter: FakeDelegateHolder())
    NotificationBackendPlugin.register(second, with: FakeRegistrar(), notificationCenter: FakeDelegateHolder())
    let flutterAppDelegate = FakeLifeCycleProvider()

    XCTAssertTrue(first.answersPassedOnNotificationCalls(delegate: flutterAppDelegate))
    XCTAssertFalse(second.answersPassedOnNotificationCalls(delegate: flutterAppDelegate))
  }

  func testDoesntAnswerCallsItsOwnDelegateForwarded() {
    let plugin = NotificationBackendPlugin()
    NotificationBackendPlugin.register(plugin, with: FakeRegistrar(), notificationCenter: FakeDelegateHolder())

    XCTAssertFalse(plugin.answersPassedOnNotificationCalls(delegate: NotificationCenterDelegate.installed))
  }

  // MARK: - setShowInForeground

  func testSetShowInForegroundStoresTheChoice() {
    let plugin = NotificationBackendPlugin()

    XCTAssertNil(call(plugin, "setShowInForeground", ["show": true]))
    XCTAssertEqual(ForegroundPresentation.showInForeground, true)

    call(plugin, "setShowInForeground", ["show": NSNull()])
    XCTAssertNil(ForegroundPresentation.showInForeground)
  }

  @discardableResult
  private func call(_ plugin: NotificationBackendPlugin, _ method: String, _ arguments: Any?) -> Any? {
    var answer: Any?
    plugin.handle(FlutterMethodCall(methodName: method, arguments: arguments)) { answer = $0 }
    return answer
  }
}

/// Stands in for `UNUserNotificationCenter`'s delegate slot.
private final class FakeDelegateHolder: NotificationDelegateHolding {
  weak var delegate: UNUserNotificationCenterDelegate?
}

/// A delegate the app set before the plugin registered.
private final class RecordingDelegate: NSObject, UNUserNotificationCenterDelegate {}

/// Stands in for `FlutterAppDelegate`.
private final class FakeLifeCycleProvider: NSObject, FlutterAppLifeCycleProvider {
  func add(_ delegate: FlutterApplicationLifeCycleDelegate) {}
}

// Tests for the events the app reports about the service's notifications:
// shown or hidden in the foreground, tapped, and found in Notification Center.
@MainActor
class AppNotificationEventsTests: XCTestCase {
  private var directory: URL!
  private var queue: EventQueue!
  private var suiteName: String!
  private var events: AppNotificationEvents!
  private var savedEvents: AppNotificationEvents!

  private let notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"
  private let now = Date(timeIntervalSince1970: 1_791_365_500)
  private let deliveredAt = Date(timeIntervalSince1970: 1_791_365_400)

  override func setUp() async throws {
    StubURLProtocol.answer = .success(204)
    StubURLProtocol.holdsRequests = false
    StubURLProtocol.requests = []
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("notification_backend_tests.\(UUID().uuidString)", isDirectory: true)
    queue = EventQueue(directory: directory)
    suiteName = "notification_backend_tests.\(UUID().uuidString)"
    events = makeEvents(sharedStateStore: nil)
    savedEvents = AppNotificationEvents.shared
    ForegroundPresentation.showInForeground = nil
  }

  override func tearDown() async throws {
    AppNotificationEvents.shared = savedEvents
    ForegroundPresentation.showInForeground = nil
    try? FileManager.default.removeItem(at: directory)
    UserDefaults().removePersistentDomain(forName: suiteName)
  }

  private func makeEvents(
    sharedStateStore: SharedStateStore?,
    reportedIds: ReportedNotificationIds = ReportedNotificationIds(file: nil)
  ) -> AppNotificationEvents {
    AppNotificationEvents(
      queue: queue,
      sharedStateStore: sharedStateStore,
      sender: EventSender(session: StubURLProtocol.session()),
      reportedIds: reportedIds,
      now: { [now] in now }
    )
  }

  private func notification(id: String? = nil, request: String = "request") -> NotificationSnapshot {
    NotificationSnapshot(userInfo: ["notification_id": id ?? notificationId], requestIdentifier: request, date: deliveredAt)
  }

  private func queued() -> [QueuedEvent] {
    events.waitForWork()
    return queue.pending()
  }

  /// The `event_type`s of `queued`, sorted: events queued in the same
  /// millisecond have no order.
  private func types(_ queued: [QueuedEvent]) -> [String] {
    queued.compactMap { $0.event["event_type"] as? String }.sorted()
  }

  private func event(_ eventType: String, in queued: [QueuedEvent]) -> [String: Any]? {
    queued.first { $0.event["event_type"] as? String == eventType }?.event
  }

  // MARK: - willPresent

  func testAHiddenNotificationIsReportedSuppressedInTheForeground() {
    XCTAssertEqual(events.willPresent(notification()), [])

    let event = queued().first?.event
    XCTAssertEqual(event?["event_type"] as? String, "suppressed")
    XCTAssertEqual(event?["reason"] as? String, "foreground")
    XCTAssertEqual(event?["occurred_at"] as? String, EventReporter.occurredAt(now))
  }

  func testAShownNotificationIsReportedDisplayed_andATapThenOnlyOpened() {
    ForegroundPresentation.showInForeground = true

    _ = events.willPresent(notification())
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    XCTAssertEqual(types(queued()), ["displayed", "opened"])
  }

  // MARK: - didReceive

  func testATapReportsDisplayedAtDeliveryThenOpened() {
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    let queued = queued()
    XCTAssertEqual(types(queued), ["displayed", "opened"])
    XCTAssertEqual(event("displayed", in: queued)?["occurred_at"] as? String, EventReporter.occurredAt(deliveredAt))
    XCTAssertEqual(event("opened", in: queued)?["occurred_at"] as? String, EventReporter.occurredAt(now))
  }

  func testTheSameResponseIsReportedOnce() {
    // A tap that launched the app can arrive through the scene and the delegate.
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    XCTAssertEqual(types(queued()), ["displayed", "opened"])
  }

  func testADismissalIsntReportedOpened() {
    events.didReceive(notification(), actionIdentifier: UNNotificationDismissActionIdentifier)

    XCTAssertEqual(types(queued()), [])
  }

  func testAnIdThatIsntAUuidIsntReported() {
    events.didReceive(notification(id: "id-1"), actionIdentifier: UNNotificationDefaultActionIdentifier)
    _ = events.willPresent(notification(id: "id-1", request: "other"))

    XCTAssertEqual(types(queued()), [])
  }

  func testATapIsSentInOneRequestWhenTheStateIsShared() {
    let sharedStateStore = SharedStateStore(defaults: UserDefaults(suiteName: suiteName)!)
    sharedStateStore.write(
      SharedState(applicationId: "application-id", baseUrl: "https://example.com/push/", subscriptionId: "subscription-id")
    )
    events = makeEvents(sharedStateStore: sharedStateStore)

    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    let sent = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.queue.pending().isEmpty }, object: nil)
    wait(for: [sent], timeout: 5)
    let sentEvents = StubURLProtocol.requests.first?.body["events"] as? [[String: Any]]
    XCTAssertEqual(StubURLProtocol.requests.count, 1)
    XCTAssertEqual(sentEvents?.compactMap { $0["event_type"] as? String }, ["displayed", "opened"])
  }

  // MARK: - Notification Center

  func testQueuesDisplayedForDeliveredNotificationsNotReportedYet() async {
    let other = "6a1d7f3f-9e1b-4a54-8b62-2d7f1f1b8c3e"
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    let count = await events.queueDisplayed(
      delivered: [notification(), notification(id: other, request: "other")],
      subscriptionId: "subscription-id"
    )

    XCTAssertEqual(count, 1)
    let displayed = queued().filter { $0.event["notification_id"] as? String == other }
    XCTAssertEqual(types(displayed), ["displayed"])
    XCTAssertEqual(displayed.first?.subscriptionId, "subscription-id")
    XCTAssertEqual(displayed.first?.event["occurred_at"] as? String, EventReporter.occurredAt(deliveredAt))
  }

  func testQueuesEachDeliveredNotificationOnce() async {
    let first = await events.queueDisplayed(delivered: [notification()], subscriptionId: nil)
    let second = await events.queueDisplayed(delivered: [notification()], subscriptionId: nil)

    XCTAssertEqual(first, 1)
    XCTAssertEqual(second, 0)
    XCTAssertEqual(types(queued()), ["displayed"])
  }

  func testAnswersOnlyOnceTheEventsAreQueued() async {
    _ = await events.queueDisplayed(delivered: [notification()], subscriptionId: nil)

    // Read without waiting for the background work: Dart's send reads the queue right after the answer.
    XCTAssertEqual(queue.pending().count, 1)
  }

  func testForgetsNotificationsNoLongerDelivered() async {
    let file = directory.appendingPathComponent("reported.json")
    events = makeEvents(sharedStateStore: nil, reportedIds: ReportedNotificationIds(file: file))
    _ = await events.queueDisplayed(delivered: [notification()], subscriptionId: nil)
    XCTAssertTrue(ReportedNotificationIds(file: file).contains(notificationId))

    _ = await events.queueDisplayed(delivered: [], subscriptionId: nil)

    XCTAssertFalse(ReportedNotificationIds(file: file).contains(notificationId))
  }

  func testRemembersReportedIdsAcrossLaunches() async {
    let file = directory.appendingPathComponent("reported.json")
    events = makeEvents(sharedStateStore: nil, reportedIds: ReportedNotificationIds(file: file))
    events.didReceive(notification(), actionIdentifier: UNNotificationDefaultActionIdentifier)

    let relaunched = makeEvents(sharedStateStore: nil, reportedIds: ReportedNotificationIds(file: file))
    let count = await relaunched.queueDisplayed(delivered: [notification()], subscriptionId: nil)

    XCTAssertEqual(count, 0)
  }

  // MARK: - reportDeliveredNotifications

  func testTheChannelMethodQueuesDisplayedForNotificationCenter() async {
    AppNotificationEvents.shared = events
    let center = FakeNotificationCenter()
    center.delivered = [notification()]
    let plugin = NotificationBackendPlugin(notificationCenter: center)

    let answer = await withCheckedContinuation { continuation in
      plugin.handle(
        FlutterMethodCall(methodName: "reportDeliveredNotifications", arguments: ["subscriptionId": "subscription-id"])
      ) { continuation.resume(returning: $0) }
    }

    XCTAssertEqual(answer as? Int, 1)
    XCTAssertEqual(queued().first?.subscriptionId, "subscription-id")
  }
}
