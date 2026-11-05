import Foundation
import PlingBuddyExtension

/// The SDK's brain behind `PlingBuddy`: the operations of `spec/api.md` on the
/// desired state, the sync engine and the event sender. One per process.
///
/// Every operation returns as soon as its change is saved on the device, never
/// after a network call (except `deleteRecipient`, whose outcome is awaited),
/// and never throws: errors go to the `ErrorReporter`.
final class Brain {
  private let store: StateStore
  private let platform: DevicePlatform
  private let reporter: ErrorReporter
  private let deviceEvents: DeviceEvents
  private let engine: SyncEngine
  private let lock = NSLock()
  private var initialized = false
  private var lifecycleStarted = false
  /// Every change to the state runs while holding it, one at a time, so the
  /// replay below never races a call from another thread: a call made during
  /// the replay waits for it, then queues or runs. Held only for local work
  /// (the state file), never across an `await`.
  private let operationLock = NSRecursiveLock()
  /// The calls waiting for an `initialize` that met a state it couldn't read
  /// yet, that `initialize` first, each with the values it validated: replayed
  /// in order once it can, nil while nothing waits. Each answers false when the
  /// state still can't be read. Guarded by `operationLock`.
  private var deferredCalls: [@MainActor () -> Bool]?
  /// The calls made while a deletion of the recipient is pending, applied in
  /// order once it ends, deleted or refused; nil while none is pending.
  /// Nothing may reach the backend under the installation after the delete,
  /// so none of them may change the state before then. Guarded by
  /// `operationLock`, so a call can't slip in between the deletion ending and
  /// the calls held before it.
  private var heldCalls: [@MainActor () -> Void]?

  @MainActor
  init(store: StateStore, queue: EventQueue, platform: DevicePlatform, client: BackendClient, reporter: ErrorReporter, clock: Clock) {
    self.store = store
    self.platform = platform
    self.reporter = reporter
    deviceEvents = DeviceEvents(store: store, queue: queue, clock: clock)
    let events = QueuedEventSender(store: store, queue: queue, client: client, clock: clock, reporter: reporter)
    engine = SyncEngine(
      store: store, queue: queue, client: client, platform: platform, clock: clock, reporter: reporter, events: events,
      deviceEvents: deviceEvents)
    engine.endDeletion = { [weak self] end in
      guard let self else { return end() }
      return self.endDeletion(end)
    }
  }

  /// Applies, in this order, `configuration` (a new scope resets the state),
  /// `externalId` (as `login` without a token; nil keeps the stored user),
  /// `recipientData` (marking only what changed) and `deviceProperties`.
  @MainActor
  func initialize(_ configuration: Configuration, externalId: String?, recipientData: RecipientData?, deviceProperties: [String: Any]?) {
    let applicationId: String
    let baseUrl: String
    do {
      applicationId = try DataRules.applicationId(configuration.applicationId)
      baseUrl = try DataRules.baseUrl(configuration.baseUrl)
    } catch {
      report(error)
      return
    }
    let validExternalId = externalId.flatMap { id in checked { try DataRules.externalId(id) } }
    let validRecipientData = recipientData.flatMap { data in checked { try Self.validate(data) } }
    let validProperties = deviceProperties.flatMap { properties in checked { try DataRules.jsonObject("deviceProperties", properties) } }
    let initializeCall = { [self] in
      applyInitialize(
        configuration, applicationId: applicationId, baseUrl: baseUrl, externalId: validExternalId,
        recipientData: validRecipientData, deviceProperties: validProperties)
    }
    operationLock.lock()
    defer { operationLock.unlock() }
    // Behind the calls that are already waiting, which were made before it.
    deferredCalls = (deferredCalls ?? []) + [initializeCall]
    // Only now, inside the lock: a call that sees it initialized waits for this initialize instead of running
    // on a state that isn't loaded yet.
    lock.lock()
    initialized = true
    lock.unlock()
    replayDeferredCalls()
  }

  /// Answers false, changing nothing, when the state can't be read yet.
  @MainActor
  private func applyInitialize(
    _ configuration: Configuration, applicationId: String, baseUrl: String, externalId validExternalId: String?,
    recipientData validRecipientData: (fields: [String: String], metadata: [String: Any]?)?, deviceProperties validProperties: [String: Any]?
  ) -> Bool {
    if store.load() == .unavailable {
      // Never written over: protected data becoming available, or the next initialize, loads it again.
      NSLog("plingbuddy: the SDK's state can't be read yet; nothing is sent until it can")
      return false
    }
    // A deletion an earlier process saved holds the calls after it too.
    if heldCalls == nil && store.read({ $0.deletion != nil }) == true { heldCalls = [] }
    if heldCalls != nil {
      // The deletion goes under the stored scope and user, so only that scope's configuration applies now:
      // another scope's identity token provider would give tokens for another backend.
      if store.read({ $0.applicationId == applicationId && $0.baseUrl == baseUrl }) == true {
        engine.identityTokenProvider = configuration.identityTokenProvider
        store.update { state in
          state.showNotificationsInForeground = configuration.showNotificationsInForeground
          state.fetchLocaleAndTimezone = configuration.fetchLocaleAndTimezone
        }
      }
      heldCalls?.append { [self] in
        _ = applyInitialize(
          configuration, applicationId: applicationId, baseUrl: baseUrl, externalId: validExternalId,
          recipientData: validRecipientData, deviceProperties: validProperties)
      }
      engine.initialized()
      startLifecycle()
      return true
    }
    engine.identityTokenProvider = configuration.identityTokenProvider
    let before = store.read { [$0.applicationId, $0.baseUrl, $0.externalId] }
    let after = store.updateInScope(applicationId: applicationId, baseUrl: baseUrl) { state -> [String?] in
      state.showNotificationsInForeground = configuration.showNotificationsInForeground
      state.fetchLocaleAndTimezone = configuration.fetchLocaleAndTimezone
      if let validExternalId { state.logIn(validExternalId) }
      if let validRecipientData { state.setRecipientData(fields: validRecipientData.fields, metadata: validRecipientData.metadata, onlyChanged: true) }
      if let validProperties { state.deviceProperties = validProperties }
      if validExternalId != nil || validRecipientData != nil || validProperties != nil { state.awaitingForeground = false }
      return [state.applicationId, state.baseUrl, state.externalId]
    }
    guard let after else { return true }
    if before != after { engine.userChanged() }
    engine.initialized()
    startLifecycle()
    return true
  }

  @MainActor
  private func startLifecycle() {
    lock.lock()
    let startLifecycle = !lifecycleStarted
    lifecycleStarted = true
    lock.unlock()
    if startLifecycle {
      platform.startLifecycle(
        onForeground: { [weak self] in self?.onForeground() }, onBackground: {},
        onEventsQueued: { [weak self] in self?.engine.requestSync() })
    }
  }

  func login(_ externalId: String, identityToken: String?) {
    guard isInitialized() else { return }
    guard let valid = checked({ try DataRules.externalId(externalId) }) else { return }
    var validToken: String?
    if let identityToken {
      guard let token = checked({ try DataRules.identityToken(identityToken) }) else { return }
      validToken = token
    }
    runOrDefer { [self] in
      let changed = store.update { state -> Bool in
        let before = state.externalId
        state.logIn(valid)
        if before != valid { state.awaitingForeground = false }
        return before != valid
      }
      guard let changed else { return }
      if changed { engine.userChanged() }
      engine.loggedIn(valid, identityToken: validToken)
    }
  }

  func logout() {
    guard isInitialized() else { return }
    runOrDefer { [self] in
      let changed = store.update { state -> Bool in
        guard state.logOut() else { return false }
        state.awaitingForeground = false
        return true
      }
      if changed == true { engine.loggedOut() }
    }
  }

  func setRecipientData(_ recipientData: RecipientData) {
    guard isInitialized(), let valid = checked({ try Self.validate(recipientData) }) else { return }
    runOrDefer { [self] in
      store.update { state in
        state.setRecipientData(fields: valid.fields, metadata: valid.metadata, onlyChanged: false)
        state.awaitingForeground = false
      }
      engine.requestSync()
    }
  }

  func setNotificationPreference(_ preference: NotificationPreference) {
    setRecipientData(RecipientData(notificationPreference: preference))
  }

  func setTags(_ tags: [String: Any]) {
    guard isInitialized(), let valid = checked({ try DataRules.tags(tags) }) else { return }
    runOrDefer { [self] in
      let stored = store.update { state -> Bool in
        guard state.setTags(valid) else { return false }
        state.awaitingForeground = false
        return true
      }
      guard stored != false else {
        reporter.report(.invalidArgument, "A recipient can have at most \(DataRules.maxTags) tags", field: "tags")
        return
      }
      engine.requestSync()
    }
  }

  func removeTags(_ keys: [String]) {
    guard isInitialized(), let valid = checked({ try DataRules.tagKeys(keys) }) else { return }
    runOrDefer { [self] in
      store.update { state in
        state.removeTags(valid)
        state.awaitingForeground = false
      }
      engine.requestSync()
    }
  }

  func setDeviceProperties(_ properties: [String: Any]) {
    guard isInitialized(), let valid = checked({ try DataRules.jsonObject("deviceProperties", properties) }) else { return }
    runOrDefer { [self] in
      store.update { state in
        state.deviceProperties = valid
        state.awaitingForeground = false
      }
      engine.requestSync()
    }
  }

  /// Erases the current user's recipient on the backend, with all their
  /// devices and history, then forgets the user on the device (`spec/api.md`,
  /// *`deleteRecipient()`*). The pending deletion is saved before this
  /// returns, so it's sent until the backend answers it for good, also after a
  /// relaunch, and calls made after this one are held until it ends. Answers
  /// the outcome of the first attempt, to await; a call while a deletion is
  /// pending joins it.
  func deleteRecipient() -> DeletionWaiter {
    guard isInitialized() else { return DeletionWaiter(answered: .refused) }
    operationLock.lock()
    defer { operationLock.unlock() }
    if deferredCalls != nil {
      // The state can't be read yet: it's saved and sent once it can.
      deferredCalls?.append { [self] in
        _ = requestDeletion()
        return true
      }
      return DeletionWaiter(answered: .pending)
    }
    return requestDeletion() ?? DeletionWaiter(answered: .refused)
  }

  /// With `operationLock` held: saves a deletion of the current user unless
  /// one is pending, and holds the calls after it. Nil without a state.
  private func requestDeletion() -> DeletionWaiter? {
    let saved = store.update { (state: State) -> Void in
      if state.deletion == nil { state.deletion = PendingDeletion(externalId: state.externalId) }
    }
    guard saved != nil else { return nil }
    if heldCalls == nil { heldCalls = [] }
    return engine.deletionRequested()
  }

  /// Ends a pending deletion with `end`, which changes the state, answers the
  /// callers and answers whether the deletion ended; only then are the calls
  /// held meanwhile applied, in order. All of it
  /// under `operationLock`, the lock `deleteRecipient` saves a deletion under,
  /// so a new deletion can't be saved in between and lose its held calls or
  /// get this one's answer.
  @MainActor
  private func endDeletion(_ end: () -> Bool) -> Bool {
    operationLock.lock()
    defer { operationLock.unlock() }
    guard end() else { return false }
    guard let calls = heldCalls else { return true }
    heldCalls = nil
    for call in calls { call() }
    return true
  }

  /// Prompts, or offers the system Settings; answers whether notifications are allowed afterwards.
  @MainActor
  func askForPermission(_ settingsPrompt: SettingsPrompt?) async -> Bool {
    guard isInitialized() else { return false }
    let status = await platform.askForPermission(settingsPrompt)
    engine.requestSync()
    return status.isAllowed
  }

  @MainActor
  func permissionStatus() async -> PermissionStatus {
    guard isInitialized() else { return .notDetermined }
    return await platform.permissionStatus()
  }

  /// The push token, only while notifications are allowed.
  @MainActor
  func pushToken() async -> String? {
    guard isInitialized(), await platform.permissionStatus().isAllowed else { return nil }
    return await engine.fetchToken()
  }

  /// Loads the state once protected data is available, if it couldn't be read
  /// before, and replays the calls that met it unreadable.
  @MainActor
  func protectedDataBecameAvailable() {
    lock.lock()
    let wasInitialized = initialized
    lock.unlock()
    guard wasInitialized else { return }
    operationLock.lock()
    defer { operationLock.unlock() }
    if deferredCalls != nil {
      replayDeferredCalls()
    } else if store.load() == .loaded {
      engine.requestSync()
    }
  }

  /// Runs the deferred calls in order, with `operationLock` held. One that
  /// still can't read the state stops the replay and keeps itself and the
  /// rest for later; when all have run, nothing waits any more.
  @MainActor
  private func replayDeferredCalls() {
    while let next = deferredCalls?.first {
      guard next() else { return }
      deferredCalls?.removeFirst()
    }
    deferredCalls = nil
  }

  /// Runs `change` now, or after the deferred calls while there are any, or once a pending deletion ends.
  private func runOrDefer(_ change: @escaping () -> Void) {
    operationLock.lock()
    defer { operationLock.unlock() }
    if deferredCalls != nil {
      deferredCalls?.append { [self] in
        runOrHold(change)
        return true
      }
    } else {
      runOrHold(change)
    }
  }

  /// With `operationLock` held.
  private func runOrHold(_ change: @escaping () -> Void) {
    if heldCalls != nil {
      heldCalls?.append(change)
    } else {
      change()
    }
  }

  private func onForeground() {
    deviceEvents.appOpened()
    engine.foreground()
  }

  private func isInitialized() -> Bool {
    lock.lock()
    let isInitialized = initialized
    lock.unlock()
    if !isInitialized { reporter.report(.notInitialized, "Call initialize before using the SDK") }
    return isInitialized
  }

  /// Runs `block`, reporting the data rule it breaks instead of throwing; nil then.
  private func checked<Value>(_ block: () throws -> Value) -> Value? {
    do {
      return try block()
    } catch {
      report(error)
      return nil
    }
  }

  private func report(_ error: Error) {
    if let invalid = error as? InvalidArgument { reporter.report(invalid) }
  }

  /// Recipient data after the data rules: the set scalar fields (country upper-cased) and the metadata.
  private static func validate(_ data: RecipientData) throws -> (fields: [String: String], metadata: [String: Any]?) {
    var fields: [String: String] = [:]
    if let email = data.email { fields[Record.email] = try DataRules.email(email) }
    if let country = data.country { fields[Record.country] = try DataRules.country(country) }
    if let language = data.language { fields[Record.language] = try DataRules.text(Record.language, language) }
    if let timezone = data.timezone { fields[Record.timezone] = try DataRules.text(Record.timezone, timezone) }
    if let preference = data.notificationPreference { fields[Record.notificationPreference] = preference.rawValue }
    let metadata = try data.metadata.map { try DataRules.jsonObject("metadata", $0) }
    return (fields, metadata)
  }
}
