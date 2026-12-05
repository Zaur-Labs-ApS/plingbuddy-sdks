import Foundation
import PlingBuddyExtension

/// Keeps the brain's `State` in one JSON file, written atomically: to
/// `<name>.tmp`, synced to disk, then renamed. One file means everything is
/// restored together or not at all, and the extension sees the old file or the
/// new one, never a mix.
///
/// The directory is excluded from backup (on the directory, because the
/// rename replaces the file and a flag on it would be lost), and every file is
/// written with `.completeUntilFirstUserAuthentication`, so the extension can
/// read it on a locked phone after the first unlock.
///
/// Every read and change runs under one short lock that never waits on the
/// network, and the file is written while it's held, so two writes can't land
/// out of order and lose a dirty mark or roll the revision back.
final class StateStore {
  /// What `load()` found.
  enum LoadResult {
    /// A state was read, or made again after a corrupt file or another device's anchor.
    case loaded
    /// There's no state yet; `initialize` makes one.
    case missing
    /// The file or the anchor can't be read yet; nothing may be sent or written.
    case unavailable
  }

  private let file: URL
  private let fileToMove: URL?
  private let eventDirectoryToMove: URL?
  private let queue: EventQueue?
  private let readAnchor: () -> String?
  private let reportStorageError: (String) -> Void
  private let lock = NSLock()
  private var state: State?
  private let fileManager = FileManager.default

  /// - Parameters:
  ///   - readAnchor: The device anchor (`identifierForVendor`), or nil if it can't be read yet. It stays on the device.
  ///   - reportStorageError: Reports a file that couldn't be written or was set aside.
  init(
    file: URL, fileToMove: URL? = nil, eventDirectoryToMove: URL? = nil, queue: EventQueue?, readAnchor: @escaping () -> String?,
    reportStorageError: @escaping (String) -> Void
  ) {
    self.file = file
    self.fileToMove = fileToMove
    self.eventDirectoryToMove = eventDirectoryToMove
    self.queue = queue
    self.readAnchor = readAnchor
    self.reportStorageError = reportStorageError
  }

  /// Reads the file, unless a state is loaded already.
  ///
  /// A file only in Application Support moves into the App Group the app now
  /// has. A file that can't be decoded, or has an unknown version, is renamed
  /// `<name>.corrupt`, reported, and the event queue is emptied: without a
  /// readable anchor the device can't tell whether its unstamped events are
  /// its own. A file made on another device, which a device-to-device transfer
  /// can copy, becomes a new installation that keeps the desired state; the
  /// queue is emptied for the same reason.
  func load() -> LoadResult {
    lock.lock()
    defer { lock.unlock() }
    if state != nil { return .loaded }
    guard let anchor = readAnchor() else { return .unavailable }
    moveIntoAppGroupIfNeeded()
    guard fileManager.fileExists(atPath: file.path) else { return .missing }
    let data: Data
    do {
      data = try Data(contentsOf: file)
    } catch {
      NSLog("plingbuddy: the state file can't be read yet")
      return .unavailable
    }
    guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let loaded = StateCodec.decode(json) else {
      setAsideCorruptFile()
      return .missing
    }
    if loaded.anchor != anchor {
      queue?.clear()
      loaded.anchor = anchor
      loaded.startNewInstallation()
      loaded.lastAcceptedToken = nil
      state = loaded
      save(loaded)
      return .loaded
    }
    state = loaded
    return .loaded
  }

  /// Runs `block` on the loaded state under the lock, or answers nil when none is loaded.
  func read<Result>(_ block: (State) -> Result) -> Result? {
    lock.lock()
    defer { lock.unlock() }
    return state.map(block)
  }

  /// Changes the loaded state under the lock and writes it. Answers nil when
  /// none is loaded. A failed write is reported, and the change stays in memory.
  @discardableResult
  func update<Result>(_ block: (State) throws -> Result) rethrows -> Result? {
    lock.lock()
    defer { lock.unlock() }
    guard let current = state else { return nil }
    let result = try block(current)
    save(current)
    return result
  }

  /// Like `update`, but answers nil also when the change couldn't be written,
  /// for a snapshot that must never be sent unsaved.
  func updateSaved<Result>(_ block: (State) -> Result) -> Result? {
    lock.lock()
    defer { lock.unlock() }
    guard let current = state else { return nil }
    let result = block(current)
    return save(current) ? result : nil
  }

  /// Makes sure a state exists for the scope (`applicationId`, `baseUrl`) and
  /// changes it with `block`. Another scope than the stored one starts over: a
  /// new installation, a reset desired state and an emptied event queue.
  /// Answers nil when the anchor can't be read yet.
  func updateInScope<Result>(applicationId: String, baseUrl: String, _ block: (State) -> Result) -> Result? {
    lock.lock()
    defer { lock.unlock() }
    if state == nil || state?.applicationId != applicationId || state?.baseUrl != baseUrl {
      guard let anchor = readAnchor() else { return nil }
      if state != nil { queue?.clear() }
      state = State(
        applicationId: applicationId, baseUrl: baseUrl, installationId: Credentials.newInstallationId(),
        installationSecret: Credentials.newInstallationSecret(), anchor: anchor)
    }
    guard let current = state else { return nil }
    let result = block(current)
    save(current)
    return result
  }

  /// Puts `newState` in place of the stored one; for tests and the conformance runner.
  func replace(_ newState: State?) {
    lock.lock()
    defer { lock.unlock() }
    state = newState
    if let newState { save(newState) } else { try? fileManager.removeItem(at: file) }
  }

  @discardableResult
  private func save(_ current: State) -> Bool {
    let temporary = file.appendingPathExtension("tmp")
    do {
      try prepareDirectory()
      let data = try JSONSerialization.data(withJSONObject: StateCodec.encode(current))
      try data.write(to: temporary, options: [.completeFileProtectionUntilFirstUserAuthentication])
      // On disk before the rename, so a power loss can't leave an empty state.
      let handle = try FileHandle(forWritingTo: temporary)
      try handle.synchronize()
      try handle.close()
      guard rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
      return true
    } catch {
      try? fileManager.removeItem(at: temporary)
      reportStorageError("The SDK's state couldn't be saved: \(type(of: error))")
      return false
    }
  }

  private func prepareDirectory() throws {
    var directory = file.deletingLastPathComponent()
    guard !fileManager.fileExists(atPath: directory.path) else { return }
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
  }

  private func moveIntoAppGroupIfNeeded() {
    // Events queued before the App Group was added would otherwise never be sent: nothing reads the old queue.
    if let eventDirectoryToMove { queue?.takeEvents(from: eventDirectoryToMove) }
    guard let fileToMove, fileManager.fileExists(atPath: fileToMove.path), !fileManager.fileExists(atPath: file.path) else { return }
    do {
      try prepareDirectory()
      try fileManager.moveItem(at: fileToMove, to: file)
    } catch {
      NSLog("plingbuddy: could not move the state into the App Group")
    }
  }

  private func setAsideCorruptFile() {
    queue?.clear()
    let corrupt = file.appendingPathExtension("corrupt")
    try? fileManager.removeItem(at: corrupt)
    if (try? fileManager.moveItem(at: file, to: corrupt)) == nil { try? fileManager.removeItem(at: file) }
    reportStorageError("The SDK's state file was unreadable and was set aside; the device starts a new installation")
  }
}

/// The writer half of the state file's codec. It stays out of the extension
/// module, which only reads the file.
extension StateCodec {
  /// The state file's JSON for `state`.
  static func encode(_ state: State) -> [String: Any] {
    var json: [String: Any] = [
      "version": version,
      "applicationId": state.applicationId,
      "baseUrl": state.baseUrl,
      "installationId": state.installationId,
      "installationSecret": state.installationSecret,
      "anchor": state.anchor,
      "revision": state.revision,
      "showNotificationsInForeground": state.showNotificationsInForeground ?? NSNull(),
      "fetchLocaleAndTimezone": state.fetchLocaleAndTimezone,
      "externalId": state.externalId ?? NSNull(),
      "record": [
        Record.fieldsKind: encode(state.record.fields),
        Record.metadataKind: encode(state.record.metadata),
        Record.tagsKind: encode(state.record.tags),
      ],
      "deviceProperties": state.deviceProperties,
      "lastAcceptedToken": state.lastAcceptedToken ?? NSNull(),
      "lastPermission": state.lastPermission ?? NSNull(),
      "nextMark": state.nextMark,
      "deletion": state.deletion.map { ["externalId": $0.externalId ?? NSNull()] as [String: Any] } ?? NSNull(),
      "awaitingForeground": state.awaitingForeground,
      "putUnconfirmed": state.putUnconfirmed,
    ]
    if let accepted = state.accepted {
      json["accepted"] = [
        "externalId": accepted.externalId ?? NSNull(),
        "providerToken": accepted.providerToken ?? NSNull(),
        "appVersion": accepted.appVersion,
        "operatingSystemVersion": accepted.operatingSystemVersion,
        "environment": accepted.environment ?? NSNull(),
        "deviceProperties": accepted.deviceProperties,
        "locale": accepted.locale,
      ]
    } else {
      json["accepted"] = NSNull()
    }
    return json
  }

  private static func encode(_ entries: [String: RecordEntry]) -> [String: Any] {
    entries.mapValues { ["value": $0.value, "mark": $0.mark] as [String: Any] }
  }
}
