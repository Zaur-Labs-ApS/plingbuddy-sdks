import Foundation
import PlingBuddyExtension

/// The device facts read before every `PUT`; the token is nil without permission.
struct DeviceFacts {
  let provider: String
  let operatingSystem: String
  let permission: PermissionStatus
  let token: String?
  let appVersion: String
  let operatingSystemVersion: String
  let environment: String?
  let locale: DeviceLocale
}

/// A desired state on its way to the backend, persisted with its revision before it's sent.
struct Snapshot {
  let installationId: String
  let baseUrl: String
  let externalId: String?
  let body: [String: Any]
  /// The dirty marks of the record entries it carried, by key.
  let carriedMarks: [String: Int64]
  /// The values that become the last accepted ones when it's accepted.
  let accepted: AcceptedValues
  /// The fields under `recipient` it carried.
  let recipientFields: Set<String>
  /// The locale fields the device's values filled in.
  let deviceFilledFields: Set<String>
  /// Whether its installation was accepted before.
  let wasAccepted: Bool
}

/// Reconciles the desired state with the backend through one idempotent `PUT`
/// (`spec/api.md`, *Sync*): while the desired state differs from what was
/// accepted, or a check-in is due, it takes a snapshot with the next revision,
/// persists it and sends it.
///
/// One write at a time, in order, across the HTTP call: each run of the loop
/// awaits the previous run's task, and the chain's tail is replaced under a
/// lock. A run starts after the main thread's current turn, so changes made in
/// one turn become one request. The engine's own flags sit under a short lock
/// that's never held across an `await`.
final class SyncEngine {
  private enum Stop { case untilInitialize, untilLogin }

  private static let tokenTimeout: Int64 = 15_000
  private static let identityErrorCodes: Set<String> = [
    "identity_mismatch", "identity_token_expired", "identity_token_required", "identity_token_invalid",
  ]
  private static let identityTokenTimeout: Int64 = 10_000
  private static let catchUpBase: Int64 = 30_000
  private static let catchUpMaximum: Int64 = 900_000
  private static let maximumDoublings = 5
  private static let maxDeviceFieldLength = 255

  private let store: StateStore
  private let queue: EventQueue
  private let client: BackendClient
  private let platform: DevicePlatform
  private let clock: Clock
  private let reporter: ErrorReporter
  private let events: QueuedEventSender
  private let deviceEvents: DeviceEvents

  // Guarded by lock, and in memory only.
  private let lock = NSLock()
  private var tail: Task<Void, Never>?
  private var syncPosted = false
  private var stop: Stop?
  // Counts initialize and login calls, so an answer to a request sent before one of them can't stop the sync after it.
  private var generation: Int64 = 0
  private var newInstallationAllowed = false
  private var checkInDue = false
  private var checkedIn = false
  private var catchUpTask: Task<Void, Never>?
  private var failedCatchUps = 0
  private var identityTokens: [String: String] = [:]
  /// Counts the times `identityTokens` was cleared, so a provider's late answer isn't stored after a clear.
  private var tokenGeneration = 0
  private var refusedDeviceFields: Set<String> = []
  private var provider: IdentityTokenProvider?

  init(
    store: StateStore, queue: EventQueue, client: BackendClient, platform: DevicePlatform, clock: Clock,
    reporter: ErrorReporter, events: QueuedEventSender, deviceEvents: DeviceEvents
  ) {
    self.store = store
    self.queue = queue
    self.client = client
    self.platform = platform
    self.clock = clock
    self.reporter = reporter
    self.events = events
    self.deviceEvents = deviceEvents
  }

  private func locked<Value>(_ body: () -> Value) -> Value {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }

  /// The app's identity token provider; a callback, so never persisted.
  var identityTokenProvider: IdentityTokenProvider? {
    get { locked { provider } }
    set { locked { provider = newValue } }
  }

  /// Every `initialize` allows one new installation again and restarts a stopped sync.
  func initialized() {
    locked {
      newInstallationAllowed = true
      stop = nil
      generation += 1
    }
    requestSync()
  }

  /// A `login`: keeps `identityToken` for `externalId` and restarts a sync an identity refusal stopped.
  func loggedIn(_ externalId: String, identityToken: String?) {
    locked {
      if stop == .untilLogin { stop = nil }
      if let identityToken { identityTokens[externalId] = identityToken }
      generation += 1
    }
    requestSync()
  }

  /// A `logout`, which needs no identity token: forgets the tokens and
  /// restarts a sync an identity refusal stopped, so the sign-out is sent. An
  /// answer to a request still in flight for the user who left no longer stops it.
  func loggedOut() {
    locked {
      if stop == .untilLogin { stop = nil }
      clearIdentityTokens()
      generation += 1
    }
    requestSync()
  }

  /// The user or the scope changed, so the identity tokens, which belong to
  /// the previous user or application, are forgotten.
  func userChanged() { locked { clearIdentityTokens() } }

  /// Call with `lock` held.
  private func clearIdentityTokens() {
    identityTokens.removeAll()
    tokenGeneration += 1
  }

  /// The app came to the foreground; the first time in the process, a check-in is due.
  func foreground() {
    locked {
      if !checkedIn {
        checkedIn = true
        checkInDue = true
      }
    }
    requestSync()
  }

  /// Runs the loop after the current turn of the main thread, then a round of the event sender.
  func requestSync() {
    locked {
      guard !syncPosted else { return }
      syncPosted = true
      let previous = tail
      tail = Task { @MainActor [weak self] in
        await previous?.value
        guard let self else { return }
        self.locked { self.syncPosted = false }
        await self.runLoop()
        self.events.requestRound()
      }
    }
  }

  /// Reads the push token, giving up after 15 s, because APNs hangs without answering when offline.
  @MainActor
  func fetchToken() async -> String? {
    let platform = platform
    return await withTimeout(milliseconds: Self.tokenTimeout, clock: clock) { await platform.pushToken() } ?? nil
  }

  @MainActor
  private func runLoop() async {
    while true {
      if locked({ stop }) != nil { return }
      guard let facts = await readFacts() else { return }
      deviceEvents.recordPermission(facts.permission)
      let (due, refused, startedIn) = locked { (checkInDue, refusedDeviceFields, generation) }
      guard let needed = store.read({ needsSending($0, facts: facts, checkInDue: due, refused: refused) }), needed else { return }
      guard let snapshot = store.updateSaved({ takeSnapshot($0, facts: facts, refused: refused) }) else {
        scheduleCatchUp(nil)
        return
      }
      let result = await put(snapshot, startedIn: startedIn)
      guard handle(snapshot, result: result, startedIn: startedIn) else { return }
    }
  }

  @MainActor
  private func readFacts() async -> DeviceFacts? {
    guard let stored = store.read({ [$0.lastAcceptedToken] }) else { return nil }
    let lastAcceptedToken = stored[0]
    let permission = await platform.permissionStatus()
    // Sending nil would take the device's pushes away until its next call, so
    // a token that can't be read is replaced by the last accepted one.
    let token = permission.isAllowed ? (await fetchToken() ?? lastAcceptedToken) : nil
    return DeviceFacts(
      provider: platform.provider,
      operatingSystem: platform.operatingSystem,
      permission: permission,
      token: token,
      appVersion: platform.appVersion().cut(toCodePoints: Self.maxDeviceFieldLength),
      operatingSystemVersion: platform.operatingSystemVersion().cut(toCodePoints: Self.maxDeviceFieldLength),
      environment: platform.apnsEnvironment(),
      locale: platform.deviceLocale())
  }

  private func needsSending(_ state: State, facts: DeviceFacts, checkInDue: Bool, refused: Set<String>) -> Bool {
    guard let accepted = state.accepted else { return true }
    return checkInDue
      || state.externalId != accepted.externalId
      || state.record.isDirty
      || Json.objectText(state.deviceProperties) != accepted.deviceProperties
      || facts.token != accepted.providerToken
      || facts.appVersion != accepted.appVersion
      || facts.operatingSystemVersion != accepted.operatingSystemVersion
      || facts.environment != accepted.environment
      || recipientCandidate(state, facts: facts, refused: refused).deviceLocale != accepted.locale
  }

  /// The record's part of a `PUT`: every dirty key, and with the locale switch
  /// on, the device's language, region and time zone for each of the three the
  /// app hasn't set. A value the device can't detect is left out, never sent as
  /// an empty string, which the backend reads as "clear".
  private func recipientCandidate(_ state: State, facts: DeviceFacts, refused: Set<String>)
    -> (recipient: [String: Any], carried: [String: Int64], deviceLocale: [String: String])
  {
    var recipient: [String: Any] = [:]
    var carried: [String: Int64] = [:]
    var deviceLocale: [String: String] = [:]
    for field in Record.appFields {
      if let entry = state.record.fields[field], entry.mark != 0 {
        recipient[field] = entry.value
        carried["\(Record.fieldsKind).\(field)"] = entry.mark
      }
    }
    for field in Record.localeFields {
      let entry = state.record.fields[field]
      if let entry, entry.mark != 0 { carried["\(Record.fieldsKind).\(field)"] = entry.mark }
      let deviceValue = state.fetchLocaleAndTimezone && !refused.contains(field) ? Self.deviceValue(facts.locale, field) : nil
      if let entry, (entry.value as? String) != "" {
        if entry.mark != 0 { recipient[field] = entry.value }
      } else if let deviceValue {
        recipient[field] = deviceValue
        deviceLocale[field] = deviceValue
      } else if let entry, entry.mark != 0 {
        recipient[field] = entry.value
      }
    }
    for (kind, entries) in [(Record.metadataKind, state.record.metadata), (Record.tagsKind, state.record.tags)] {
      let dirty = entries.filter { $0.value.mark != 0 }
      guard !dirty.isEmpty else { continue }
      var part: [String: Any] = [:]
      for (key, entry) in dirty {
        part[key] = entry.value
        carried["\(kind).\(key)"] = entry.mark
      }
      recipient[kind] = part
    }
    return (recipient, carried, deviceLocale)
  }

  private static func deviceValue(_ locale: DeviceLocale, _ field: String) -> String? {
    let value: String?
    switch field {
    case Record.language: value = locale.language
    case Record.country: value = locale.region
    default: value = locale.timezone
    }
    guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return value
  }

  private func takeSnapshot(_ state: State, facts: DeviceFacts, refused: Set<String>) -> Snapshot {
    let candidate = recipientCandidate(state, facts: facts, refused: refused)
    state.revision += 1
    var body: [String: Any] = [
      "application_id": state.applicationId,
      "installation_secret": state.installationSecret,
      "revision": state.revision,
      "external_id": state.externalId ?? NSNull(),
      "provider": facts.provider,
      "provider_token": facts.token ?? NSNull(),
      "is_subscribed": facts.token != nil,
      "app_version": facts.appVersion,
      "operating_system": facts.operatingSystem,
      "operating_system_version": facts.operatingSystemVersion,
      "device_properties": state.deviceProperties,
    ]
    if !candidate.recipient.isEmpty { body["recipient"] = candidate.recipient }
    if let environment = facts.environment { body["environment"] = environment }
    return Snapshot(
      installationId: state.installationId,
      baseUrl: state.baseUrl,
      externalId: state.externalId,
      body: body,
      carriedMarks: candidate.carried,
      accepted: AcceptedValues(
        externalId: state.externalId, providerToken: facts.token, appVersion: facts.appVersion,
        operatingSystemVersion: facts.operatingSystemVersion, environment: facts.environment,
        deviceProperties: Json.objectText(state.deviceProperties), locale: candidate.deviceLocale),
      recipientFields: Set(candidate.recipient.keys),
      deviceFilledFields: Set(candidate.deviceLocale.keys),
      wasAccepted: state.isAccepted)
  }

  /// Sends `snapshot`, with the user's identity token when there's one, and
  /// handles the identity refusals (`spec/api.md`, *Identity*). Answers nil
  /// when an identity refusal ended the run.
  @MainActor
  private func put(_ snapshot: Snapshot, startedIn: Int64) async -> BackendResult? {
    let externalId = snapshot.externalId
    var token: String?
    if let externalId {
      if let held = locked({ identityTokens[externalId] }) {
        token = held
      } else if case .token(let answer) = await askProvider(externalId) {
        token = answer
      }
    }
    var askedAgain = false
    let url = snapshot.baseUrl + "sdk/v1/installations/\(snapshot.installationId)/"
    let body = Json.objectText(snapshot.body)
    while true {
      let headers = token.map { ["Authorization": "Bearer \($0)"] } ?? [:]
      let result = await client.send(HttpRequest(method: "PUT", url: url, body: body, headers: headers), budget: .registration)
      guard case .answered(let response) = result, response.status == 401 || response.status == 403 else { return result }
      let code = Json.object(from: response.body)?["error_code"] as? String
      // Without an identity error_code, the refusal came from something in between, such as a proxy: the token
      // stays for the catch-up's resend, and handle() reports access_denied.
      guard let code, Self.identityErrorCodes.contains(code) else { return result }
      let sentToken = token
      // A login or initialize since the request started may have fixed what was refused; its own run sends again.
      let superseded = locked { () -> Bool in
        if let externalId, identityTokens[externalId] == sentToken { identityTokens[externalId] = nil }
        return generation != startedIn
      }
      switch code {
      case "identity_mismatch":
        if superseded { return nil }
        reporter.report(.identityMismatch, "The identity token is for another user than the one signed in")
        stopSync(.untilLogin, startedIn: startedIn)
        return nil
      case "identity_token_expired", "identity_token_required", "identity_token_invalid":
        if superseded { return nil }
        guard let externalId, identityTokenProvider != nil, !askedAgain else {
          let message = identityTokenProvider == nil
            ? "The application verifies identities, but no identity token provider was given"
            : "The service keeps refusing the identity tokens the provider gives"
          reporter.report(.identitySetupError, message)
          stopSync(.untilLogin, startedIn: startedIn)
          return nil
        }
        askedAgain = true
        // Sending without a token would only be refused again, so only a token sends it.
        switch await askProvider(externalId) {
        case .token(let answer):
          token = answer
        case .failed:
          // It may have one later, e.g. once the app's backend is reachable: the catch-up asks again.
          scheduleCatchUp(nil)
          return nil
        case .noToken:
          if locked({ generation != startedIn }) { return nil }
          reporter.report(.identitySetupError, "The identity token provider gave no token for the signed-in user")
          stopSync(.untilLogin, startedIn: startedIn)
          return nil
        }
      default:
        return result
      }
    }
  }

  /// What the identity token provider gave when asked.
  private enum ProviderAnswer {
    case token(String)
    /// No provider, an answer of nil, or a token that breaks the data rules (reported).
    case noToken
    /// It threw (reported by type), a framework's provider failed (reported by
    /// the framework), or it didn't answer in time: it may have one when asked later.
    case failed
  }

  @MainActor
  private func askProvider(_ externalId: String) async -> ProviderAnswer {
    guard let provider = identityTokenProvider else { return .noToken }
    let askedIn = locked { tokenGeneration }
    // withTimeout answers nil for a timeout, and the provider's own outcome otherwise.
    let outcome = await withTimeout(milliseconds: Self.identityTokenTimeout, clock: clock) { () async -> Result<String?, Error> in
      do { return .success(try await provider(externalId)) } catch { return .failure(error) }
    }
    let answered: String?
    switch outcome {
    case nil:
      return .failed
    case .failure(is IdentityTokenRequestFailed), .failure(is CancellationError):
      return .failed
    case .failure(let error):
      // Only the type: the provider's own error can hold its credentials, such as a request's Authorization header.
      reporter.report(.identitySetupError, "The identity token provider failed with \(type(of: error))")
      return .failed
    case .success(let value):
      answered = value
    }
    guard let answer = answered else { return .noToken }
    do {
      let token = try DataRules.identityToken(answer)
      // A token asked for before a user or scope change belongs to what was left: it may go with the request
      // it was asked for, but it's never kept for the next one, which can go to another backend.
      locked { if tokenGeneration == askedIn { identityTokens[externalId] = token } }
      return .token(token)
    } catch let invalid as InvalidArgument {
      reporter.report(invalid)
      return .noToken
    } catch {
      return .noToken
    }
  }

  /// Handles the answer to `snapshot`; answers whether the loop goes on.
  @MainActor
  private func handle(_ snapshot: Snapshot, result: BackendResult?, startedIn: Int64) -> Bool {
    guard let result else { return false }
    let response: HttpResponse
    switch result {
    case .unreachable:
      reporter.report(.unreachable, "The service couldn't be reached; the SDK sends again later")
      scheduleCatchUp(nil)
      return false
    case .rateLimited(let wait):
      reporter.report(.rateLimited, "The service rate limited the SDK; it sends again after the wait")
      scheduleCatchUp(wait)
      return false
    case .answered(let answered):
      response = answered
    }
    // The scope changed while the request was in flight: its answer is for an installation that's gone.
    if store.read({ $0.installationId }) != snapshot.installationId { return true }
    switch response.status {
    case 200...299:
      return accepted(snapshot, status: response.status)
    case 409:
      return conflict(response, startedIn: startedIn)
    case 400:
      return refused(snapshot, response: response, startedIn: startedIn)
    case 404:
      return notFound(snapshot, startedIn: startedIn)
    case 300...399:
      // A redirect is never followed, so the secret stays with the configured host.
      reporter.report(.requestRefused, "The service redirected the request; check the base URL")
      stopSync(.untilInitialize, startedIn: startedIn)
      return false
    case 401, 403:
      // Identity refusals were handled in put(), so this one came from something in between, such as a proxy or firewall.
      reporter.report(
        .accessDenied, "The service answered \(response.status) without an identity error; check for a proxy or firewall in between. The SDK sends again later")
      scheduleCatchUp(nil)
      return false
    default:
      reporter.report(.serverError, "The service answered \(response.status); the SDK sends again later")
      scheduleCatchUp(nil)
      return false
    }
  }

  private func accepted(_ snapshot: Snapshot, status: Int) -> Bool {
    let token = snapshot.accepted.providerToken
    let previousToken = store.update { state -> String? in
      let previous = state.lastAcceptedToken
      state.accepted = snapshot.accepted
      if let token { state.lastAcceptedToken = token }
      state.record.accept(snapshot.carriedMarks)
      // The backend recreated an installation it had accepted before, so its recipient may lack the record.
      if status == 201 && snapshot.wasAccepted { state.markWholeRecordDirty() }
      return previous
    } ?? nil
    if let token, let previousToken, previousToken != token { deviceEvents.tokenRefreshed() }
    locked {
      checkInDue = false
      catchUpTask?.cancel()
      catchUpTask = nil
      failedCatchUps = 0
    }
    return true
  }

  /// A 409: an older attempt than the stored one. The next snapshot takes the stored revision + 1.
  private func conflict(_ response: HttpResponse, startedIn: Int64) -> Bool {
    guard let stored = (Json.object(from: response.body)?["revision"] as? NSNumber)?.int64Value else {
      reporter.report(.requestRefused, "The service answered 409 without a revision")
      stopSync(.untilInitialize, startedIn: startedIn)
      return false
    }
    store.update { $0.revision = max($0.revision, stored) }
    return true
  }

  /// A 400 (`spec/api.md`, *Refusals*): a refused field never blocks the token, permission and check-in for good.
  private func refused(_ snapshot: Snapshot, response: HttpResponse, startedIn: Int64) -> Bool {
    guard let body = Json.object(from: response.body) else {
      reporter.report(.requestRefused, "The service refused the request")
      stopSync(.untilInitialize, startedIn: startedIn)
      return false
    }
    let keys = Set(body.keys)
    if keys.contains("application_id") {
      reporter.report(.invalidApplication, "The service doesn't know the application id", field: "applicationId")
      stopSync(.untilInitialize, startedIn: startedIn)
      return false
    }
    if let unknown = keys.subtracting(["external_id", "recipient", "device_properties"]).sorted().first {
      reporter.report(.requestRefused, "The service refused the request's \(unknown)", field: unknown)
      stopSync(.untilInitialize, startedIn: startedIn)
      return false
    }
    if keys.contains("recipient") {
      let named = Set((body["recipient"] as? [String: Any])?.keys.map { $0 } ?? [])
      let dropped = named.intersection(snapshot.recipientFields)
      guard !dropped.isEmpty else {
        for field in snapshot.recipientFields.sorted().map(Record.apiName) {
          reporter.report(.fieldRefused, "The service refused the recipient data; the \(field) may be wrong", field: field)
        }
        reporter.report(.requestRefused, "The service refused the recipient data; the SDK stops until the next initialize")
        stopSync(.untilInitialize, startedIn: startedIn)
        return false
      }
      store.update { state in for field in dropped { drop(state, snapshot: snapshot, field: field) } }
      for field in dropped.sorted().map(Record.apiName) {
        reporter.report(.fieldRefused, "The service refused the \(field); it was dropped", field: field)
      }
    }
    // Dropping a recipient field always changes the next request. A refusal that leaves it the same would
    // only be sent again and again, so when nothing else changes, it stops the sync.
    var changed = keys.contains("recipient")
    var stopUntil = Stop.untilLogin
    if keys.contains("device_properties") {
      // Properties the app set while the request was in flight weren't refused.
      let unchanged = store.update { state -> Bool in
        let refused = Json.objectText(state.deviceProperties) == snapshot.accepted.deviceProperties
        if refused { state.deviceProperties = [:] }
        return refused && snapshot.accepted.deviceProperties == Json.objectText([:])
      }
      if unchanged == true { stopUntil = .untilInitialize } else { changed = true }
      reporter.report(.fieldRefused, "The service refused the device properties; they were dropped", field: "deviceProperties")
    }
    if keys.contains("external_id") {
      // A user change like login's: what was set since belongs to the refused user. A later login wasn't refused.
      let outcome = store.update { state -> Revert in
        guard state.externalId == snapshot.externalId else { return .superseded }
        guard state.accepted?.externalId != snapshot.externalId else { return .sameUser }
        state.externalId = state.accepted?.externalId
        state.record.clear()
        return .reverted
      }
      if outcome == .reverted { userChanged() }
      if outcome != .sameUser { changed = true }
      reporter.report(.externalIdRefused, "The service refused the external id; the previous user is kept", field: "externalId")
    }
    if !changed {
      stopSync(stopUntil, startedIn: startedIn)
      return false
    }
    return true
  }

  /// What a refused external id did to the stored user.
  private enum Revert { case reverted, superseded, sameUser }

  /// Drops what the refused snapshot carried for `field`, but not what was set again since, by its mark.
  private func drop(_ state: State, snapshot: Snapshot, field: String) {
    switch field {
    case Record.metadataKind, Record.tagsKind:
      for (key, mark) in snapshot.carriedMarks where key.hasPrefix("\(field).") {
        let name = String(key.dropFirst(field.count + 1))
        if field == Record.metadataKind {
          if state.record.metadata[name]?.mark == mark { state.record.metadata[name] = nil }
        } else if state.record.tags[name]?.mark == mark {
          state.record.tags[name] = nil
        }
      }
    default:
      if let mark = snapshot.carriedMarks["\(Record.fieldsKind).\(field)"], state.record.fields[field]?.mark == mark {
        state.record.fields[field] = nil
      }
      if snapshot.deviceFilledFields.contains(field) { locked { _ = refusedDeviceFields.insert(field) } }
    }
  }

  /// A 404: the installation exists with another secret, from damaged state or
  /// someone who read the id in a log and created it first. One new
  /// installation per `initialize`; a second 404 is a setup error.
  private func notFound(_ snapshot: Snapshot, startedIn: Int64) -> Bool {
    let allowed = locked { () -> Bool in
      let allowed = newInstallationAllowed
      newInstallationAllowed = false
      return allowed
    }
    guard allowed else {
      reporter.report(.setupError, "The service refused a new installation too; check the base URL")
      stopSync(.untilInitialize, startedIn: startedIn)
      return false
    }
    store.update { state in if state.installationId == snapshot.installationId { state.startNewInstallation() } }
    queue.remove(queue.pending().filter { $0.installationId == snapshot.installationId }.map(\.name))
    return true
  }

  /// One catch-up timer: a 429 waits its Retry-After, anything else 30 s, doubling up to 15 minutes.
  private func scheduleCatchUp(_ waitMilliseconds: Int64?) {
    locked {
      let delay = waitMilliseconds ?? min(Self.catchUpBase << min(failedCatchUps, Self.maximumDoublings), Self.catchUpMaximum)
      if waitMilliseconds == nil { failedCatchUps += 1 }
      catchUpTask?.cancel()
      let clock = clock
      catchUpTask = Task { @MainActor [weak self] in
        do { try await clock.sleep(milliseconds: delay) } catch { return }
        self?.requestSync()
      }
    }
  }

  /// Stops the sync, unless an initialize or login since `startedIn` restarted it already.
  private func stopSync(_ reason: Stop, startedIn: Int64) {
    locked {
      guard startedIn == generation else { return }
      stop = reason
      catchUpTask?.cancel()
      catchUpTask = nil
    }
  }
}
