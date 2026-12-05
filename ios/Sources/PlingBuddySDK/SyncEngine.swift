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
  /// Whether an earlier `PUT` was already unconfirmed when this one was taken.
  let followedUnconfirmed: Bool
}

/// The answer to a `deleteRecipient` call: given once, to any number of
/// callers awaiting it, from any thread.
final class DeletionWaiter: @unchecked Sendable {
  private let lock = NSLock()
  private var outcome: DeletionOutcome?
  private var waiting: [CheckedContinuation<DeletionOutcome, Never>] = []

  /// A waiter that's answered already with `outcome`, or not yet when nil.
  init(answered outcome: DeletionOutcome? = nil) {
    self.outcome = outcome
  }

  /// Gives the outcome; a later answer is ignored.
  func answer(_ value: DeletionOutcome) {
    lock.lock()
    guard outcome == nil else {
      lock.unlock()
      return
    }
    outcome = value
    let continuations = waiting
    waiting = []
    lock.unlock()
    for continuation in continuations { continuation.resume(returning: value) }
  }

  /// The outcome, once it's given.
  var value: DeletionOutcome {
    get async {
      await withCheckedContinuation { continuation in
        lock.lock()
        if let outcome {
          lock.unlock()
          continuation.resume(returning: outcome)
        } else {
          waiting.append(continuation)
          lock.unlock()
        }
      }
    }
  }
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
  /// The callers of `deleteRecipient` waiting for its outcome, numbered in order.
  private var deletionWaiters: [(number: Int64, waiter: DeletionWaiter)] = []
  private var lastWaiterNumber: Int64 = 0
  /// A refusal of the pending deletion whose drop couldn't be saved yet, which the next run saves first.
  private var unsavedRefusal = false

  /// Runs the end of a pending deletion, deleted or refused, which answers
  /// whether the deletion ended: the brain runs it under its operation lock
  /// and, if it ended, applies the calls it held meanwhile, so a
  /// `deleteRecipient` from another thread lands wholly before the end or
  /// wholly after it. Set once, by the brain that owns the engine; without
  /// one, the end runs alone.
  var endDeletion: (@MainActor (_ end: () -> Bool) -> Bool)?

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

  /// The app called `deleteRecipient`, and the pending deletion is saved.
  /// Restarts a stopped sync, and answers the outcome of the next attempt:
  /// deleted or refused when the deletion ends, pending when the attempt fails
  /// for now. A request in flight can no longer stop the sync, so its refusal
  /// is met again by the deletion's own run.
  func deletionRequested() -> DeletionWaiter {
    let waiter = DeletionWaiter()
    locked {
      lastWaiterNumber += 1
      deletionWaiters.append((lastWaiterNumber, waiter))
      // Asked again, the deletion gets a new attempt rather than the earlier refusal.
      unsavedRefusal = false
      stop = nil
      generation += 1
    }
    requestSync()
    return waiter
  }

  /// Answers the waiters numbered up to `upTo`, or all of them when nil.
  private func answerWaiters(_ outcome: DeletionOutcome, upTo: Int64? = nil) {
    let due = locked { () -> [DeletionWaiter] in
      let isDue = { (number: Int64) in upTo.map { number <= $0 } ?? true }
      let due = deletionWaiters.filter { isDue($0.number) }.map(\.waiter)
      deletionWaiters.removeAll { isDue($0.number) }
      return due
    }
    for waiter in due { waiter.answer(outcome) }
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

  /// The app came to the foreground; the first time in the process, a
  /// check-in is due. It ends the wait of an installation made by a deletion.
  func foreground() {
    locked {
      if !checkedIn {
        checkedIn = true
        checkInDue = true
      }
    }
    if store.read({ $0.awaitingForeground }) == true { store.update { $0.awaitingForeground = false } }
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
    // Callers who asked before this run get its outcome; a later caller's own run attempts again.
    let waitingBefore = locked { lastWaiterNumber }
    await loop()
    answerWaiters(.pending, upTo: waitingBefore)
  }

  @MainActor
  private func loop() async {
    while true {
      // Before the stop: a refusal that stopped the sync still has to drop the deletion and free the held calls.
      if locked({ unsavedRefusal }) && !deletionRefused() { return }
      if locked({ stop }) != nil { return }
      guard let step = store.read({ deletionStep($0) }) else { return }
      if step == .refused {
        guard deletionRefused() else { return }
        continue
      }
      if step == .delete {
        guard await delete(startedIn: locked { generation }) else { return }
        continue
      }
      guard let facts = await readFacts() else { return }
      deviceEvents.recordPermission(facts.permission)
      let (due, refused, startedIn) = locked { (checkInDue, refusedDeviceFields, generation) }
      if step == .noDeletion {
        guard let needed = store.read({ needsSending($0, facts: facts, checkInDue: due, refused: refused) }), needed else { return }
      }
      guard let snapshot = store.updateSaved({ takeSnapshot($0, facts: facts, refused: refused) }) else {
        scheduleCatchUp(nil)
        return
      }
      let result = await put(snapshot, startedIn: startedIn)
      guard handle(snapshot, result: result, startedIn: startedIn) else {
        // The PUT the deletion waited for stopped the sync, so the device never got on the user to delete.
        if step == .finishingPut && locked({ stop }) != nil { deletionRefused() }
        return
      }
    }
  }

  /// What a pending deletion needs next (`spec/api.md`, *Deleting the recipient*).
  private enum DeletionStep { case noDeletion, refused, finishingPut, delete }

  private func deletionStep(_ state: State) -> DeletionStep {
    guard let deletion = state.deletion else { return .noDeletion }
    // The backend refused the login, and the user reverted: the device never got on the user to delete.
    if state.externalId != deletion.externalId { return .refused }
    // The backend deletes the recipient the device is on there, which must be the user to delete. An
    // unconfirmed PUT, such as a logout whose answer was lost, may have moved it off the accepted user.
    let onDeletionUser = state.accepted?.externalId == deletion.externalId && !state.putUnconfirmed
    return onDeletionUser ? .delete : .finishingPut
  }

  /// Sends the pending deletion with the installation's credentials, and the
  /// user's identity token when there's one. Answers whether the loop goes on.
  @MainActor
  private func delete(startedIn: Int64) async -> Bool {
    // The backend asks that no events batch arrives after the delete.
    await events.awaitRunningRounds()
    guard
      let request = store.read({ state in
        (
          url: state.baseUrl + "sdk/v1/installations/\(state.installationId)/delete-recipient/",
          body: Json.objectText(["application_id": state.applicationId, "installation_secret": state.installationSecret]),
          externalId: state.deletion?.externalId
        )
      })
    else { return false }
    let sent = await sendWithIdentity(externalId: request.externalId, startedIn: startedIn) { headers in
      HttpRequest(method: "POST", url: request.url, body: request.body, headers: headers)
    }
    switch sent {
    case .answered(let result):
      return deletionAnswered(result)
    case .refused(let code, let message):
      reporter.report(code, message)
      return deletionRefused()
    case .providerFailed:
      scheduleCatchUp(nil)
      return false
    case .superseded:
      // An initialize since it started may have brought another provider: the next turn of the loop sends again.
      return true
    }
  }

  /// Handles the answer to a delete; answers whether the loop goes on.
  @MainActor
  private func deletionAnswered(_ result: BackendResult) -> Bool {
    let response: HttpResponse
    switch result {
    case .unreachable:
      reporter.report(.unreachable, "The service couldn't be reached; the SDK sends the deletion again later")
      scheduleCatchUp(nil)
      return false
    case .rateLimited(let wait):
      reporter.report(.rateLimited, "The service rate limited the deletion; it's sent again after the wait")
      scheduleCatchUp(wait)
      return false
    case .answered(let answered):
      response = answered
    }
    switch response.status {
    // A 404 is also what a retry of a delete that went through gets.
    case 200...299, 404:
      deleted()
      return true
    case 400:
      if Json.object(from: response.body)?["application_id"] != nil {
        reporter.report(.invalidApplication, "The service doesn't know the application id", field: "applicationId")
      } else {
        reporter.report(.requestRefused, "The service refused the deletion")
      }
    case 300...399:
      reporter.report(.requestRefused, "The service redirected the deletion; check the base URL")
    case 403 where Json.object(from: response.body)?["error_code"] as? String == "identity_verification_required":
      reporter.report(
        .identityVerificationRequired,
        "A signed-in user can only be deleted when the application verifies identities; the app's backend has to erase them another way")
    case 401, 403:
      reporter.report(
        .accessDenied,
        "The service answered \(response.status) without an identity error; check for a proxy or firewall in between. The SDK sends the deletion again later")
      scheduleCatchUp(nil)
      return false
    default:
      reporter.report(.serverError, "The service answered \(response.status); the SDK sends the deletion again later")
      scheduleCatchUp(nil)
      return false
    }
    return deletionRefused()
  }

  /// The backend deleted the recipient: the device forgets the user, and its
  /// new installation waits for the next foreground. The events left are about
  /// the user it erased.
  @MainActor
  private func deleted() {
    finishDeletion { [self] in
      // Emptied first: killed in between, or if the reset can't be saved, the file still has the deletion pending, and the next launch sends it again (404) and empties it again.
      queue.clear()
      store.update { $0.forgetDeletedUser() }
      locked {
        clearIdentityTokens()
        refusedDeviceFields.removeAll()
        generation += 1
        catchUpTask?.cancel()
        catchUpTask = nil
        failedCatchUps = 0
      }
      answerWaiters(.deleted)
      return true
    }
  }

  /// The deletion won't happen: it's dropped, and nothing else on the device
  /// changes. Answers whether the loop goes on. A drop that can't be saved
  /// would leave the deletion pending in the file, to be sent after a relaunch
  /// although the app heard `refused`, so it stays pending until a later run
  /// drops it, also while the sync is stopped.
  @MainActor
  @discardableResult
  private func deletionRefused() -> Bool {
    finishDeletion { [self] in
      var deletion: PendingDeletion?
      let dropped =
        store.updateSaved { (state: State) -> Void in
          deletion = state.deletion
          state.deletion = nil
        } != nil
      locked { unsavedRefusal = !dropped }
      if dropped {
        answerWaiters(.refused)
      } else {
        store.update { $0.deletion = deletion }
        scheduleCatchUp(nil)
      }
      return dropped
    }
  }

  @MainActor
  @discardableResult
  private func finishDeletion(_ end: () -> Bool) -> Bool {
    if let endDeletion { return endDeletion(end) }
    return end()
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
    // A new installation made by a deletion waits for a foreground, unless the app gives it something to send.
    if state.awaitingForeground && state.accepted == nil && !state.hasAppData { return false }
    guard let accepted = state.accepted else { return true }
    return checkInDue
      || state.putUnconfirmed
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
    let followedUnconfirmed = state.putUnconfirmed
    state.revision += 1
    state.putUnconfirmed = true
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
      wasAccepted: state.isAccepted,
      followedUnconfirmed: followedUnconfirmed)
  }

  /// Sends `snapshot`, with the user's identity token when there's one, and
  /// handles the identity refusals (`spec/api.md`, *Identity*). Answers nil
  /// when an identity refusal ended the run.
  @MainActor
  private func put(_ snapshot: Snapshot, startedIn: Int64) async -> BackendResult? {
    let url = snapshot.baseUrl + "sdk/v1/installations/\(snapshot.installationId)/"
    let body = Json.objectText(snapshot.body)
    let sent = await sendWithIdentity(externalId: snapshot.externalId, startedIn: startedIn) { headers in
      HttpRequest(method: "PUT", url: url, body: body, headers: headers)
    }
    switch sent {
    case .answered(let result):
      return result
    case .refused(let code, let message):
      reporter.report(code, message)
      stopSync(.untilLogin, startedIn: startedIn)
      return nil
    case .providerFailed:
      // It may have one later, e.g. once the app's backend is reachable: the catch-up asks again.
      scheduleCatchUp(nil)
      return nil
    case .superseded:
      return nil
    }
  }

  /// How a request sent with the identity flow ended.
  private enum IdentitySend {
    /// An answer that isn't an identity refusal, or no answer.
    case answered(BackendResult)
    /// An identity refusal a new token can't fix, to report as the code.
    case refused(ErrorCode, String)
    /// The provider failed after a refusal; it may have a token later.
    case providerFailed
    /// A login or initialize since the request started may have fixed what was refused; its own run sends again.
    case superseded
  }

  /// Sends the request `build` makes, with `externalId`'s identity token when
  /// there's one, asking the provider again once after a refusal of the token
  /// (`spec/api.md`, *Identity*).
  @MainActor
  private func sendWithIdentity(externalId: String?, startedIn: Int64, build: ([String: String]) -> HttpRequest) async -> IdentitySend {
    var token: String?
    if let externalId {
      if let held = locked({ identityTokens[externalId] }) {
        token = held
      } else if case .token(let answer) = await askProvider(externalId) {
        token = answer
      }
    }
    var askedAgain = false
    while true {
      let headers = token.map { ["Authorization": "Bearer \($0)"] } ?? [:]
      let result = await client.send(build(headers), budget: .registration)
      guard case .answered(let response) = result, response.status == 401 || response.status == 403 else { return .answered(result) }
      let code = Json.object(from: response.body)?["error_code"] as? String
      // Without an identity error_code, the refusal came from something in between, such as a proxy: the token
      // stays for the catch-up's resend, and the caller reports access_denied.
      guard let code, Self.identityErrorCodes.contains(code) else { return .answered(result) }
      let sentToken = token
      let superseded = locked { () -> Bool in
        if let externalId, identityTokens[externalId] == sentToken { identityTokens[externalId] = nil }
        return generation != startedIn
      }
      if superseded { return .superseded }
      if code == "identity_mismatch" {
        return .refused(.identityMismatch, "The identity token is for another user than the one signed in")
      }
      guard let externalId, identityTokenProvider != nil, !askedAgain else {
        let message = identityTokenProvider == nil
          ? "The application verifies identities, but no identity token provider was given"
          : "The service keeps refusing the identity tokens the provider gives"
        return .refused(.identitySetupError, message)
      }
      askedAgain = true
      // Sending without a token would only be refused again, so only a token sends it.
      switch await askProvider(externalId) {
      case .token(let answer):
        token = answer
      case .failed:
        return .providerFailed
      case .noToken:
        if locked({ generation != startedIn }) { return .superseded }
        return .refused(.identitySetupError, "The identity token provider gave no token for the signed-in user")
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
      state.putUnconfirmed = false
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
    // Nothing of a refused PUT is stored, so only an earlier unanswered one can have moved the device.
    store.update { $0.putUnconfirmed = snapshot.followedUnconfirmed }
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
