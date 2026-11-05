import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

@MainActor
final class BridgeTests: XCTestCase {
  /// Records each operation as text, answering what the tests set.
  @MainActor
  private final class FakeTarget: BridgeTarget {
    var calls: [String] = []
    var reportError: ((PlingBuddyError) -> Void)?
    var provider: IdentityTokenProvider?

    func initialize(_ configuration: Configuration, externalId: String?, recipientData: RecipientData?, deviceProperties: [String: Any]?) {
      provider = configuration.identityTokenProvider
      calls.append(
        "initialize \(configuration.applicationId) \(configuration.baseUrl) \(String(describing: configuration.showNotificationsInForeground)) "
          + "\(configuration.fetchLocaleAndTimezone) provider=\(provider != nil) \(externalId ?? "nil") "
          + "\(recipientData.map { "\($0.email ?? "nil") \(Json.text($0.metadata))" } ?? "nil") \(deviceProperties.map { Json.text($0) } ?? "nil")")
    }
    func login(_ externalId: String, identityToken: String?) { calls.append("login \(externalId) \(identityToken ?? "nil")") }
    func logout() { calls.append("logout") }
    func setRecipientData(_ recipientData: RecipientData) {
      calls.append(
        "setRecipientData \(recipientData.email ?? "nil") \(recipientData.country ?? "nil") \(recipientData.language ?? "nil")"
          + " \(recipientData.notificationPreference?.rawValue ?? "nil")")
    }
    func setNotificationPreference(_ preference: NotificationPreference) { calls.append("setNotificationPreference \(preference.rawValue)") }
    func setTags(_ tags: [String: Any]) { calls.append("setTags \(Json.text(tags))") }
    func removeTags(_ keys: [String]) { calls.append("removeTags \(keys)") }
    func setDeviceProperties(_ properties: [String: Any]) { calls.append("setDeviceProperties \(Json.text(properties))") }
    func deleteRecipient() -> DeletionWaiter {
      calls.append("deleteRecipient")
      return DeletionWaiter(answered: .pending)
    }
    func askForPermission(_ settingsPrompt: SettingsPrompt?) async -> Bool {
      calls.append("askForPermission \(settingsPrompt?.title ?? "nil")")
      return true
    }
    func permissionStatus() async -> PermissionStatus {
      calls.append("permissionStatus")
      return .provisional
    }
    func pushToken() async -> String? {
      calls.append("pushToken")
      return "push-token"
    }
    func setErrorListener(_ listener: ((PlingBuddyError) -> Void)?) { reportError = listener }
  }

  private let target = FakeTarget()
  private var events: [(String, String)] = []

  private func handle(_ bridge: Bridge, _ command: String, _ arguments: String) async -> String {
    var answer = "no answer"
    bridge.handle(command, argumentsJson: arguments) { result, code, _ in answer = code.map { "error \($0)" } ?? result ?? "nil" }
    for _ in 0..<20 { await Task.yield() }
    return answer
  }

  func testEveryCommandReachesItsOperationWithTheBridgesDefaults() async {
    let bridge = Bridge(target: target, clock: SystemClock())
    let table: [(String, String, String, String)] = [
      ("initialize", #"{"applicationId": "app-1"}"#, "initialize app-1 https://app.plingbuddy.com/ nil false provider=false nil nil nil", "null"),
      (
        "initialize",
        #"{"applicationId": "app-1", "baseUrl": "https://staging.plingbuddy.com/", "showNotificationsInForeground": false, "fetchLocaleAndTimezone": true, "hasIdentityTokenProvider": true, "externalId": "user-1", "recipientData": {"email": "a@example.com", "metadata": {"plan": "pro"}}, "deviceProperties": {"model": "iPhone"}, "unknown": 1}"#,
        #"initialize app-1 https://staging.plingbuddy.com/ Optional(false) true provider=true user-1 a@example.com {"plan":"pro"} {"model":"iPhone"}"#,
        "null"
      ),
      ("login", #"{"externalId": "user-1", "identityToken": "token-a"}"#, "login user-1 token-a", "null"),
      ("login", #"{"externalId": "user-1"}"#, "login user-1 nil", "null"),
      ("logout", "{}", "logout", "null"),
      ("setRecipientData", #"{"email": "", "country": "dk", "language": null, "notificationPreference": "required"}"#, "setRecipientData  dk nil required", "null"),
      ("setNotificationPreference", #"{"preference": "all"}"#, "setNotificationPreference all", "null"),
      ("setTags", #"{"tags": {"plan": "pro"}}"#, #"setTags {"plan":"pro"}"#, "null"),
      ("removeTags", #"{"keys": ["plan"]}"#, #"removeTags ["plan"]"#, "null"),
      ("setDeviceProperties", #"{"properties": {"model": "iPhone"}}"#, #"setDeviceProperties {"model":"iPhone"}"#, "null"),
      ("askForPermission", "{}", "askForPermission nil", "true"),
      ("askForPermission", #"{"settingsPrompt": {"title": "Notifications"}}"#, "askForPermission Notifications", "true"),
      ("permissionStatus", "", "permissionStatus", #""provisional""#),
      ("pushToken", "{}", "pushToken", #""push-token""#),
      ("deleteRecipient", "{}", "deleteRecipient", #""pending""#),
    ]
    for (command, arguments, expectedCall, result) in table {
      target.calls = []

      let answer = await handle(bridge, command, arguments)

      XCTAssertEqual(answer, result, command)
      XCTAssertEqual(target.calls, [expectedCall], command)
    }
  }

  func testACommandThatCantBeRunAnswersAnErrorAndRunsNothing() async {
    let bridge = Bridge(target: target, clock: SystemClock())
    let table: [(String, String, String)] = [
      ("unknownCommand", "{}", "error not_implemented"),
      ("initialize", "{}", "error malformed_arguments"),
      ("initialize", #"{"applicationId": 1}"#, "error malformed_arguments"),
      ("login", "[]", "error malformed_arguments"),
      ("setTags", #"{"tags": ["plan"]}"#, "error malformed_arguments"),
      ("removeTags", #"{"keys": [1]}"#, "error malformed_arguments"),
      ("setNotificationPreference", "{}", "error malformed_arguments"),
      ("setNotificationPreference", #"{"preference": "promotional"}"#, "error malformed_arguments"),
      ("setRecipientData", #"{"notificationPreference": "ALL"}"#, "error malformed_arguments"),
      ("initialize", #"{"applicationId": "app-1", "fetchLocaleAndTimezone": "yes"}"#, "error malformed_arguments"),
    ]
    for (command, arguments, expected) in table {
      let answer = await handle(bridge, command, arguments)
      XCTAssertEqual(answer, expected, "\(command) \(arguments)")
    }
    XCTAssertEqual(target.calls, [])
  }

  func testErrorsBecomeEventsAndWaitForAListener() async {
    let bridge = Bridge(target: target, clock: SystemClock())
    for index in 0..<52 { target.reportError?(PlingBuddyError(code: "unreachable", message: "error \(index)", field: nil, transient: true)) }
    for _ in 0..<20 { await Task.yield() }

    bridge.setEventListener { [unowned self] in self.events.append(($0, $1)) }
    target.reportError?(PlingBuddyError(code: "invalid_argument", message: "late", field: "email", transient: false))
    for _ in 0..<20 { await Task.yield() }

    XCTAssertEqual(events.count, 51)
    XCTAssertEqual(Json.object(from: events.first?.1 ?? "")?["message"] as? String, "error 2", "the oldest two were dropped")
    let last = Json.object(from: events.last?.1 ?? "") ?? [:]
    XCTAssertEqual(events.last?.0, "error")
    XCTAssertEqual(last["code"] as? String, "invalid_argument")
    XCTAssertEqual(last["field"] as? String, "email")
    XCTAssertEqual(last["transient"] as? Bool, false)
  }

  func testAnIdentityTokenRequestIsAnsweredByItsReply() async throws {
    let bridge = Bridge(target: target, clock: SystemClock())
    _ = await handle(bridge, "initialize", #"{"applicationId": "app-1", "hasIdentityTokenProvider": true}"#)
    let provider = target.provider!
    let token = Task { @MainActor in try await provider("user-1") }
    for _ in 0..<20 { await Task.yield() }

    bridge.setEventListener { [unowned self] in self.events.append(($0, $1)) }
    XCTAssertEqual(events.map(\.0), ["identityTokenRequested"], "an open request is delivered when a listener attaches")
    let request = Json.object(from: events[0].1) ?? [:]
    XCTAssertEqual(request["externalId"] as? String, "user-1")
    _ = await handle(bridge, "provideIdentityToken", #"{"requestId": "another-request", "token": "wrong"}"#)
    _ = await handle(bridge, "provideIdentityToken", #"{"requestId": "\#(request["requestId"] as? String ?? "")", "token": "token-a"}"#)

    let value = try await token.value
    XCTAssertEqual(value, "token-a")
  }

  func testAReplyTellsATokenNoTokenAndAFailureApart() async {
    let cases = [(#""token": "token-a""#, "token-a"), (#""token": null"#, "no token"), (#""failed": true, "token": "ignored""#, "failed")]
    for (reply, expected) in cases {
      let bridge = Bridge(target: target, clock: SystemClock())
      _ = await handle(bridge, "initialize", #"{"applicationId": "app-1", "hasIdentityTokenProvider": true}"#)
      let provider = target.provider!
      let answer = Task { @MainActor () -> String in
        do {
          return try await provider("user-1") ?? "no token"
        } catch is IdentityTokenRequestFailed {
          return "failed"
        } catch {
          return "threw \(error)"
        }
      }
      for _ in 0..<20 { await Task.yield() }
      var requests: [String] = []
      bridge.setEventListener { _, payload in requests.append(payload) }
      let requestId = Json.object(from: requests.last ?? "")?["requestId"] as? String ?? ""

      _ = await handle(bridge, "provideIdentityToken", "{\"requestId\": \"\(requestId)\", \(reply)}")

      let outcome = await answer.value
      XCTAssertEqual(outcome, expected, reply)
    }
  }

  func testAnUnansweredIdentityTokenRequestFailsAfterTenSeconds() async {
    let activity = Activity()
    let clock = FakeClock(start: Date(), activity: activity)
    let bridge = Bridge(target: target, clock: clock)
    _ = await handle(bridge, "initialize", #"{"applicationId": "app-1", "hasIdentityTokenProvider": true}"#)
    let provider = target.provider!
    let token = Task { @MainActor () -> Error? in
      do {
        _ = try await provider("user-1")
        return nil
      } catch {
        return error
      }
    }
    for _ in 0..<20 { await Task.yield() }

    clock.set(milliseconds: 9_999)
    XCTAssertFalse(clock.wakeDue())
    clock.set(milliseconds: 10_000)
    XCTAssertTrue(clock.wakeDue())

    let failure = await token.value
    XCTAssertTrue(failure is IdentityTokenRequestFailed, "so the SDK asks again later")
    bridge.setEventListener { [unowned self] in self.events.append(($0, $1)) }
    XCTAssertTrue(events.isEmpty, "an expired request isn't delivered")
  }
}
