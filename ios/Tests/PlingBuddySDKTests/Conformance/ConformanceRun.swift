import Foundation
import XCTest

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

/// Runs one conformance scenario against the real `Brain`, with a fake
/// backend, clock and platform, as `spec/conformance/README.md` describes.
/// Failures are collected rather than thrown, prefixed with the scenario's name.
@MainActor
final class ConformanceRun {
  private let scenario: [String: Any]
  private let name: String
  private let directory: URL
  private let activity = Activity()
  private let placeholders = Placeholders()
  private let clock: FakeClock
  private let backend: FakeBackend
  private let queue: EventQueue
  private let file: URL
  private var platform: FakePlatform!
  private var brain: Brain!
  private var errors: [PlingBuddyError] = []
  private var identityTokenRequests: [String] = []
  private var results: [String: Any?] = [:]
  private var answered: Set<String> = []
  private(set) var failures: [String] = []

  init(scenario: [String: Any], directory: URL) {
    self.scenario = scenario
    name = scenario["name"] as? String ?? "unnamed"
    self.directory = directory
    let start = ISO8601DateFormatter().date(from: "2026-10-01T10:00:00Z")!
    clock = FakeClock(start: start, activity: activity)
    backend = FakeBackend(activity: activity)
    let clock = clock
    queue = EventQueue(directory: directory.appendingPathComponent("events", isDirectory: true), clock: { clock.now })
    file = directory.appendingPathComponent("plingbuddy_state", isDirectory: true).appendingPathComponent("state.json")
  }

  private func fail(_ message: String) { failures.append("\(name): \(message)") }

  func run() async {
    let given = scenario["given"] as? [String: Any] ?? [:]
    platform = FakePlatform(given: given["platform"] as? [String: Any], clock: clock, activity: activity)
    let backendJson = given["backend"] as? [String: Any]
    for seed in backendJson?["installations"] as? [[String: Any]] ?? [] {
      backend.seed(
        id: placeholders.given(seed["id"] as? String ?? ""), secret: placeholders.given(seed["secret"] as? String ?? ""),
        revision: (seed["revision"] as? NSNumber)?.int64Value ?? 0, createdRevision: (seed["createdRevision"] as? NSNumber)?.int64Value ?? 0)
    }
    if let state = given["state"] as? [String: Any] { writeGivenState(state) }
    backend.addAnswers(backendJson?["answers"] as? [[String: Any]] ?? [], placeholders: placeholders)
    for queued in given["queue"] as? [[String: Any]] ?? [] {
      let stamp = (queued["installation"] as? String).map(placeholders.given)
      for _ in 0..<((queued["repeat"] as? NSNumber)?.intValue ?? 1) {
        queue.add(endpoint: endpoint(queued["endpoint"]), installationId: stamp, event: queued["event"] as? [String: Any] ?? [:])
      }
    }
    startProcess(inForeground: platform.inForeground)
    for (index, step) in (scenario["when"] as? [[String: Any]] ?? []).enumerated() {
      await runStep(String(index), step)
    }
    check(scenario["then"] as? [String: Any] ?? [:], where: "then")
    clock.dropSleepers()
    backend.forgetHeld()
  }

  private func startProcess(inForeground: Bool) {
    clock.dropSleepers()
    backend.forgetHeld()
    platform.newProcess(inForeground: inForeground)
    let reporter = ErrorReporter(post: { $0() })
    reporter.listener = { [weak self] in self?.errors.append($0) }
    let store = StateStore(
      file: file, queue: queue, readAnchor: { [platform] in platform?.anchor },
      reportStorageError: { reporter.report(.storageError, $0) })
    brain = Brain(store: store, queue: queue, platform: platform, client: BackendClient(transport: backend, clock: clock), reporter: reporter, clock: clock)
  }

  /// Runs posted work, and wakes sleepers due now, until nothing happens any more.
  private func settle() async {
    var quiet = 0
    while quiet < 60 {
      let before = activity.count
      _ = clock.wakeDue()
      await Task.yield()
      quiet = activity.count == before ? quiet + 1 : 0
    }
  }

  /// Moves the clock by `milliseconds`, waking sleepers in deadline order and settling after each.
  private func advance(by milliseconds: Int64) async {
    let target = clock.currentMilliseconds() + milliseconds
    while let deadline = clock.earliestDeadline(atOrBefore: target) {
      clock.set(milliseconds: max(deadline, clock.currentMilliseconds()))
      await settle()
    }
    clock.set(milliseconds: target)
    await settle()
  }

  private func runStep(_ key: String, _ step: [String: Any]) async {
    if step["call"] != nil {
      call(key, step)
      await settle()
    } else if let calls = step["together"] as? [[String: Any]] {
      for (index, call) in calls.enumerated() { self.call("\(key).\(index)", call) }
      await settle()
    } else if let lifecycle = step["lifecycle"] as? String {
      switch lifecycle {
      case "foreground": platform.foreground()
      case "background": platform.background()
      case "relaunch": startProcess(inForeground: step["inForeground"] as? Bool ?? true)
      default: fail("unknown lifecycle step \(lifecycle)")
      }
      await settle()
    } else if let milliseconds = (step["advance"] as? NSNumber)?.int64Value {
      await advance(by: milliseconds)
    } else if let facts = step["platform"] as? [String: Any] {
      platform.apply(facts)
    } else if step["release"] != nil {
      if !backend.release() { fail("step \(key): no request is held") }
      await settle()
    } else if let queued = step["queue"] as? [String: Any] {
      let stamp = EventCredentials.from(StateFile.read(file))?.installationId
      queue.add(endpoint: endpoint(queued["endpoint"]), installationId: stamp, event: queued["event"] as? [String: Any] ?? [:])
    } else if let answers = (step["backend"] as? [String: Any])?["answers"] as? [[String: Any]] {
      backend.addAnswers(answers, placeholders: placeholders)
    } else if let expected = step["expect"] as? [String: Any] {
      check(expected, where: "step \(key)")
    } else {
      fail("unknown step \(step)")
    }
  }

  private func call(_ key: String, _ step: [String: Any]) {
    let arguments = step["arguments"] as? [String: Any] ?? [:]
    let brain = brain!
    switch step["call"] as? String {
    case "initialize":
      brain.initialize(
        configuration(arguments), externalId: arguments["externalId"] as? String,
        recipientData: (arguments["recipientData"] as? [String: Any]).map(recipientData), deviceProperties: arguments["deviceProperties"] as? [String: Any])
    case "login": brain.login(arguments["externalId"] as? String ?? "", identityToken: arguments["identityToken"] as? String)
    case "logout": brain.logout()
    case "setRecipientData": brain.setRecipientData(recipientData(arguments))
    case "setNotificationPreference": brain.setNotificationPreference(NotificationPreference(rawValue: arguments["preference"] as? String ?? "")!)
    case "setTags": brain.setTags(arguments["tags"] as? [String: Any] ?? [:])
    case "removeTags": brain.removeTags(arguments["keys"] as? [String] ?? [])
    case "setDeviceProperties": brain.setDeviceProperties(arguments["properties"] as? [String: Any] ?? [:])
    case "askForPermission": answer(key) { await brain.askForPermission(nil) }
    case "permissionStatus": answer(key) { await brain.permissionStatus().rawValue }
    case "pushToken": answer(key) { await brain.pushToken() }
    case "deleteRecipient":
      // Saved before the call returns, as when an app awaits it.
      let waiter = brain.deleteRecipient()
      answer(key) { await waiter.value.rawValue }
    default: fail("unknown operation \(String(describing: step["call"]))")
    }
  }

  /// Runs an operation that answers something, recording its answer under `key` once it's there.
  private func answer(_ key: String, _ operation: @escaping @MainActor () async -> Any?) {
    Task { @MainActor in
      let value = await operation()
      results[key] = value
      answered.insert(key)
      activity.bump()
    }
  }

  private func configuration(_ arguments: [String: Any]) -> Configuration {
    var provider: IdentityTokenProvider?
    if let answers = arguments["identityTokenProvider"] as? [Any] {
      var remaining = answers
      provider = { [weak self] externalId in
        let answer = await MainActor.run { () -> Any? in
          self?.activity.bump()
          self?.identityTokenRequests.append(externalId)
          return remaining.isEmpty ? nil : remaining.removeFirst()
        }
        if let failure = answer as? [String: Any], let message = failure["fails"] as? String { throw ProviderFailure(message: message) }
        return answer as? String
      }
    }
    return Configuration(
      applicationId: arguments["applicationId"] as? String ?? "",
      baseUrl: arguments["baseUrl"] as? String ?? PlingBuddy.productionUrl,
      showNotificationsInForeground: arguments["showNotificationsInForeground"] as? Bool,
      fetchLocaleAndTimezone: arguments["fetchLocaleAndTimezone"] as? Bool ?? false,
      identityTokenProvider: provider)
  }

  private func recipientData(_ json: [String: Any]) -> RecipientData {
    RecipientData(
      email: json["email"] as? String, country: json["country"] as? String, language: json["language"] as? String,
      timezone: json["timezone"] as? String, metadata: json["metadata"] as? [String: Any],
      notificationPreference: (json["notificationPreference"] as? String).map { NotificationPreference(rawValue: $0)! })
  }

  private func endpoint(_ value: Any?) -> EventEndpoint { EventEndpoint(rawValue: value as? String ?? "") ?? .devices }

  private func writeGivenState(_ json: [String: Any]) {
    func text(_ key: String) -> String? { (json[key] as? String).map(placeholders.given) }
    let state = State(
      applicationId: text("applicationId") ?? "", baseUrl: text("baseUrl") ?? "",
      installationId: text("installationId") ?? Credentials.newInstallationId(),
      installationSecret: text("installationSecret") ?? Credentials.newInstallationSecret(),
      anchor: text("anchor") ?? platform.anchor ?? "device-a")
    state.revision = (json["revision"] as? NSNumber)?.int64Value ?? 0
    state.externalId = json["externalId"] as? String
    for (key, value) in json["recipient"] as? [String: Any] ?? [:] {
      switch key {
      case Record.metadataKind: for (entryKey, entryValue) in value as? [String: Any] ?? [:] { state.record.metadata[entryKey] = RecordEntry(value: entryValue, mark: 0) }
      case Record.tagsKind: for (entryKey, entryValue) in value as? [String: Any] ?? [:] { state.record.tags[entryKey] = RecordEntry(value: entryValue, mark: 0) }
      default: state.record.fields[key] = RecordEntry(value: value, mark: 0)
      }
    }
    for key in json["dirty"] as? [String] ?? [] {
      let entry: RecordEntry?
      if key.hasPrefix("\(Record.metadataKind).") {
        entry = state.record.metadata[String(key.dropFirst(Record.metadataKind.count + 1))]
      } else if key.hasPrefix("\(Record.tagsKind).") {
        entry = state.record.tags[String(key.dropFirst(Record.tagsKind.count + 1))]
      } else {
        entry = state.record.fields[key]
      }
      entry?.mark = state.newMark()
    }
    state.deviceProperties = json["deviceProperties"] as? [String: Any] ?? [:]
    state.lastAcceptedToken = json["lastAcceptedToken"] as? String
    state.lastPermission = json["lastPermission"] as? String
    if json["accepted"] as? Bool == true {
      let facts = platform.facts
      state.accepted = AcceptedValues(
        externalId: state.externalId, providerToken: state.lastAcceptedToken, appVersion: facts.appVersion.cut(toCodePoints: 255),
        operatingSystemVersion: facts.operatingSystemVersion.cut(toCodePoints: 255), environment: facts.environment,
        deviceProperties: Json.objectText(state.deviceProperties), locale: [:])
      if !backend.knows(state.installationId) {
        backend.seed(id: state.installationId, secret: state.installationSecret, revision: state.revision, createdRevision: 1)
      }
    }
    StateStore(file: file, queue: nil, readAnchor: { nil }, reportStorageError: { _ in }).replace(state)
  }

  /// Checks `then` (or an `expect` step) in the README's order, so `puts` binds placeholders first.
  private func check(_ expected: [String: Any], where location: String) {
    let label = "(\(location))"
    let puts = backend.requests.filter { $0.kind == "put" }
    let deletes = backend.requests.filter { $0.kind == "delete" }
    let eventRequests = backend.requests.filter { $0.kind == "notifications" || $0.kind == "devices" }
    if let expectedPuts = expected["puts"] as? [[String: Any]] {
      if expectedPuts.count != puts.count {
        fail("\(label) \(puts.count) PUTs sent, expected \(expectedPuts.count): \(puts.map { Json.text($0.body) })")
      } else {
        for (index, (entry, request)) in zip(expectedPuts, puts).enumerated() { checkPut(entry, request, label: "\(label) PUT \(index) \(Json.text(request.body))") }
      }
    }
    if let count = (expected["putCount"] as? NSNumber)?.intValue, count != puts.count { fail("\(label) putCount \(puts.count), expected \(count)") }
    if let expectedDeletes = expected["deletes"] as? [[String: Any]] {
      if expectedDeletes.count != deletes.count {
        fail("\(label) \(deletes.count) deletes sent, expected \(expectedDeletes.count): \(deletes.map(\.url))")
      } else {
        for (index, (entry, request)) in zip(expectedDeletes, deletes).enumerated() {
          let where_ = "\(label) delete \(index) \(Json.text(request.body))"
          if let installation = entry["installation"] as? String, !placeholders.match(installation, request.installationId) { fail("\(where_): installation") }
          if let body = entry["body"], !placeholders.matches(body, request.body) { fail("\(where_): body should be \(Json.text(body))") }
          if entry.keys.contains("authorization") {
            let expectedHeader = (entry["authorization"] as? String).map { "Bearer \($0)" }
            if expectedHeader != request.headers["Authorization"] { fail("\(where_): authorization \(request.headers["Authorization"] ?? "nil")") }
          }
        }
      }
    }
    if let count = (expected["deleteCount"] as? NSNumber)?.intValue, count != deletes.count { fail("\(label) deleteCount \(deletes.count), expected \(count)") }
    if let expectedEvents = expected["events"] as? [[String: Any]] {
      if expectedEvents.count != eventRequests.count {
        fail("\(label) \(eventRequests.count) event requests, expected \(expectedEvents.count): \(eventRequests.map { ($0.kind, types($0)) })")
      } else {
        for (index, (entry, request)) in zip(expectedEvents, eventRequests).enumerated() {
          let where_ = "\(label) event request \(index)"
          if entry["endpoint"] as? String != request.kind { fail("\(where_): endpoint \(request.kind)") }
          if let installation = entry["installation"] as? String, !placeholders.match(installation, request.installationId) { fail("\(where_): installation") }
          if let expectedTypes = entry["types"] as? [String], expectedTypes.sorted() != types(request).sorted() { fail("\(where_): types \(types(request))") }
          if let count = (entry["count"] as? NSNumber)?.intValue, count != types(request).count { fail("\(where_): count \(types(request).count)") }
        }
      }
    }
    if let expectedState = expected["state"] as? [String: Any] { checkState(expectedState, label: label) }
    if let expectedQueue = expected["queue"] as? [[String: Any]] { checkQueue(expectedQueue, label: label) }
    if let expectedErrors = expected["errors"] as? [[String: Any]] {
      if expectedErrors.count != errors.count {
        fail("\(label) errors \(errors.map { "\($0.code) \($0.field ?? "")" }), expected \(expectedErrors.count)")
      } else {
        for (index, (entry, error)) in zip(expectedErrors, errors).enumerated() {
          if entry["code"] as? String != error.code { fail("\(label) error \(index): \(error.code)") }
          if entry.keys.contains("field"), entry["field"] as? String != error.field { fail("\(label) error \(index) field: \(error.field ?? "nil")") }
          if let transient = entry["transient"] as? Bool, transient != error.transient { fail("\(label) error \(index) transient: \(error.transient)") }
        }
      }
    }
    for excluded in expected["errorTextExcludes"] as? [String] ?? [] {
      guard let text = placeholders.substitute(excluded) else {
        fail("\(label) \(excluded) isn't bound")
        continue
      }
      for error in errors where [error.code, error.message, error.field ?? ""].contains(where: { $0.contains(text) }) {
        fail("\(label) an error contains \(text): \(error)")
      }
    }
    for (key, expectedValue) in expected["results"] as? [String: Any] ?? [:] {
      if !answered.contains(key) {
        fail("\(label) the call of step \(key) hasn't answered")
      } else if !placeholders.matches(expectedValue, results[key] ?? nil) {
        fail("\(label) result of step \(key) is \(String(describing: results[key]))")
      }
    }
    if let expectedRequests = expected["identityTokenRequests"] as? [String], expectedRequests != identityTokenRequests {
      fail("\(label) identityTokenRequests \(identityTokenRequests)")
    }
  }

  private func checkPut(_ entry: [String: Any], _ request: FakeBackend.Recorded, label: String) {
    if let installation = entry["installation"] as? String, !placeholders.match(installation, request.installationId) { fail("\(label): installation") }
    if let revision = (entry["revision"] as? NSNumber)?.int64Value, revision != (request.body["revision"] as? NSNumber)?.int64Value { fail("\(label): revision") }
    for (key, value) in entry["body"] as? [String: Any] ?? [:] where !(request.body.keys.contains(key) && placeholders.matches(value, request.body[key])) {
      fail("\(label): \(key) should be \(Json.text(value))")
    }
    for key in entry["absent"] as? [String] ?? [] where request.body.keys.contains(key) { fail("\(label): \(key) should be absent") }
    if entry.keys.contains("authorization") {
      let expected = (entry["authorization"] as? String).map { "Bearer \($0)" }
      if expected != request.headers["Authorization"] { fail("\(label): authorization \(request.headers["Authorization"] ?? "nil")") }
    }
    if let url = entry["url"] as? String, placeholders.substitute(url) != request.url { fail("\(label): url \(request.url)") }
  }

  private func types(_ request: FakeBackend.Recorded) -> [String] {
    (request.body["events"] as? [[String: Any]] ?? []).compactMap { $0["event_type"] as? String }
  }

  private func checkState(_ expected: [String: Any], label: String) {
    guard let state = StateFile.read(file) else { return fail("\(label) no state was stored") }
    for (key, value) in expected {
      let ok: Bool
      switch key {
      case "installationId": ok = placeholders.match(value as? String ?? "", state.installationId)
      case "revision": ok = (value as? NSNumber)?.int64Value == state.revision
      case "accepted": ok = (value as? Bool) == state.isAccepted
      case "externalId": ok = (value as? String) == state.externalId
      case "applicationId": ok = (value as? String) == state.applicationId
      case "baseUrl": ok = (value as? String) == state.baseUrl
      case "lastPermission": ok = (value as? String) == state.lastPermission
      case "lastAcceptedToken": ok = (value as? String) == state.lastAcceptedToken
      default: ok = false
      }
      if !ok { fail("\(label) state \(key)") }
    }
  }

  private func checkQueue(_ expected: [[String: Any]], label: String) {
    var remaining = queue.pending().map { ($0.endpoint.rawValue, $0.installationId, $0.event["event_type"] as? String ?? "") }
    guard expected.count == remaining.count else { return fail("\(label) queue holds \(remaining)") }
    for entry in expected {
      let expectedInstallation = entry["installation"] as? String
      guard let index = remaining.firstIndex(where: { endpoint, installation, type in
        endpoint == entry["endpoint"] as? String && type == entry["type"] as? String
          && (expectedInstallation == nil ? installation == nil : placeholders.match(expectedInstallation!, installation))
      }) else { return fail("\(label) queue lacks \(entry); it holds \(remaining)") }
      remaining.remove(at: index)
    }
  }
}

/// What a scenario's provider throws for an answer of `{"fails": "<message>"}`.
private struct ProviderFailure: Error {
  let message: String
}
