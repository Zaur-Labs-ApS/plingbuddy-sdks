import Foundation
import PlingBuddyExtension

/// The SDK's brain behind `PlingBuddy`: the operations of `spec/api.md` on the
/// desired state, the sync engine and the event sender. One per process.
///
/// Every operation returns as soon as its change is saved on the device, never
/// after a network call, and never throws: errors go to the `ErrorReporter`.
final class Brain {
  private let store: StateStore
  private let platform: DevicePlatform
  private let reporter: ErrorReporter
  private let deviceEvents: DeviceEvents
  private let engine: SyncEngine
  private let lock = NSLock()
  private var initialized = false
  private var lifecycleStarted = false
  /// The calls waiting for an `initialize` that is running or met a state it
  /// couldn't read yet, that `initialize` first, each with the values it
  /// validated: replayed in order once it can, nil while nothing waits. Each
  /// answers false when the state still can't be read. Guarded by `lock`, as
  /// is `replaying`.
  private var deferredCalls: [@MainActor () -> Bool]?
  private var replaying = false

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
    lock.lock()
    initialized = true
    lock.unlock()
    let initializeCall = { [self] in
      applyInitialize(
        configuration, applicationId: applicationId, baseUrl: baseUrl, externalId: validExternalId,
        recipientData: validRecipientData, deviceProperties: validProperties)
    }
    // Queued even when the state can be read, so calls made earlier come first, and calls made from other
    // threads while it loads queue behind it instead of meeting an unloaded state.
    lock.lock()
    deferredCalls = (deferredCalls ?? []) + [initializeCall]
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
    engine.identityTokenProvider = configuration.identityTokenProvider
    let before = store.read { [$0.applicationId, $0.baseUrl, $0.externalId] }
    let after = store.updateInScope(applicationId: applicationId, baseUrl: baseUrl) { state -> [String?] in
      state.showNotificationsInForeground = configuration.showNotificationsInForeground
      state.fetchLocaleAndTimezone = configuration.fetchLocaleAndTimezone
      if let validExternalId { state.logIn(validExternalId) }
      if let validRecipientData { state.setRecipientData(fields: validRecipientData.fields, metadata: validRecipientData.metadata, onlyChanged: true) }
      if let validProperties { state.deviceProperties = validProperties }
      return [state.applicationId, state.baseUrl, state.externalId]
    }
    guard let after else { return true }
    if before != after { engine.userChanged() }
    engine.initialized()
    lock.lock()
    let startLifecycle = !lifecycleStarted
    lifecycleStarted = true
    lock.unlock()
    if startLifecycle {
      platform.startLifecycle(
        onForeground: { [weak self] in self?.onForeground() }, onBackground: {},
        onEventsQueued: { [weak self] in self?.engine.requestSync() })
    }
    return true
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
      if store.update({ $0.logOut() }) == true { engine.loggedOut() }
    }
  }

  func setRecipientData(_ recipientData: RecipientData) {
    guard isInitialized(), let valid = checked({ try Self.validate(recipientData) }) else { return }
    runOrDefer { [self] in
      store.update { $0.setRecipientData(fields: valid.fields, metadata: valid.metadata, onlyChanged: false) }
      engine.requestSync()
    }
  }

  func setTags(_ tags: [String: Any]) {
    guard isInitialized(), let valid = checked({ try DataRules.tags(tags) }) else { return }
    runOrDefer { [self] in
      guard store.update({ $0.setTags(valid) }) != false else {
        reporter.report(.invalidArgument, "A recipient can have at most \(DataRules.maxTags) tags", field: "tags")
        return
      }
      engine.requestSync()
    }
  }

  func removeTags(_ keys: [String]) {
    guard isInitialized(), let valid = checked({ try DataRules.tagKeys(keys) }) else { return }
    runOrDefer { [self] in
      store.update { $0.removeTags(valid) }
      engine.requestSync()
    }
  }

  func setDeviceProperties(_ properties: [String: Any]) {
    guard isInitialized(), let valid = checked({ try DataRules.jsonObject("deviceProperties", properties) }) else { return }
    runOrDefer { [self] in
      store.update { $0.deviceProperties = valid }
      engine.requestSync()
    }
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
    if !replayDeferredCalls(), store.load() == .loaded {
      engine.requestSync()
    }
  }

  /// Runs the deferred calls in order, and answers whether there were any. A
  /// call is taken off the list only once it ran, so calls made meanwhile,
  /// from any thread, queue behind it; one that still can't read the state
  /// keeps itself and the rest for later.
  @MainActor
  @discardableResult
  private func replayDeferredCalls() -> Bool {
    lock.lock()
    guard deferredCalls != nil else {
      lock.unlock()
      return false
    }
    guard !replaying else {
      lock.unlock()
      return true
    }
    replaying = true
    lock.unlock()
    defer {
      lock.lock()
      replaying = false
      lock.unlock()
    }
    while true {
      lock.lock()
      guard let next = deferredCalls?.first else {
        deferredCalls = nil
        lock.unlock()
        break
      }
      lock.unlock()
      guard next() else { break }
      lock.lock()
      deferredCalls?.removeFirst()
      lock.unlock()
    }
    return true
  }

  /// Keeps `call` for the replay while an `initialize` waits for the state; answers whether it did.
  private func deferred(_ call: @escaping @MainActor () -> Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard deferredCalls != nil else { return false }
    deferredCalls?.append(call)
    return true
  }

  /// Runs `change` now, or after the deferred calls while there are any.
  private func runOrDefer(_ change: @escaping () -> Void) {
    if !deferred({ change(); return true }) { change() }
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
    let metadata = try data.metadata.map { try DataRules.jsonObject("metadata", $0) }
    return (fields, metadata)
  }
}
