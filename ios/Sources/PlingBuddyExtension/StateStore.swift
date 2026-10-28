import Foundation

/// Where the state file and the event queue live (`docs/design/native-brain.md` 4.1).
///
/// With an App Group (the `PlingBuddyAppGroup` key in the target's Info.plist),
/// they're in its container, so the app and its Notification Service Extension
/// share them; otherwise in the app's Application Support. The file names hold
/// the host app's bundle id, so two apps sharing one App Group don't share state.
public struct StateLocation {
  /// The Info.plist key holding the App Group id.
  public static let appGroupInfoPlistKey = "PlingBuddyAppGroup"
  static let stateDirectoryName = "plingbuddy_state"
  static let eventDirectoryName = "plingbuddy_events"

  public let stateFile: URL
  public let eventDirectory: URL
  /// The state file in Application Support, which moves into the App Group once the app has one.
  public let fileToMove: URL?

  private static let logLock = NSLock()
  static var loggedUnavailableContainer = false

  /// The location for this process: the app's, or the extension's, which
  /// reads its host app's bundle id from its containing app. Nil when there's
  /// nowhere to keep it, such as an extension without a usable App Group.
  public static func current(bundle: Bundle = .main) -> StateLocation? {
    let isExtension = bundle.bundleURL.pathExtension == "appex"
    let hostBundleId = isExtension
      ? Bundle(url: bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent())?.bundleIdentifier
      : bundle.bundleIdentifier
    return resolve(
      appGroup: bundle.object(forInfoDictionaryKey: appGroupInfoPlistKey) as? String,
      hostBundleId: hostBundleId ?? "app",
      isExtension: isExtension,
      containerURL: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) },
      applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
      log: { NSLog("%@", $0) })
  }

  /// `current(bundle:)` with its lookups passed in, for tests.
  static func resolve(
    appGroup: String?,
    hostBundleId: String,
    isExtension: Bool,
    containerURL: (String) -> URL?,
    applicationSupport: URL?,
    log: (String) -> Void
  ) -> StateLocation? {
    let fileName = "plingbuddy_state-\(hostBundleId).json"
    let supportFile = applicationSupport?.appendingPathComponent(stateDirectoryName, isDirectory: true).appendingPathComponent(fileName)
    if let group = appGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
      if let container = containerURL(group) {
        return StateLocation(
          stateFile: container.appendingPathComponent(stateDirectoryName, isDirectory: true).appendingPathComponent(fileName),
          eventDirectory: container.appendingPathComponent(eventDirectoryName, isDirectory: true)
            .appendingPathComponent(hostBundleId, isDirectory: true),
          fileToMove: isExtension ? nil : supportFile)
      }
      // UserDefaults(suiteName:) would succeed without the entitlement too; the container tells.
      logLock.lock()
      if !loggedUnavailableContainer {
        loggedUnavailableContainer = true
        log("plingbuddy: can't open the App Group \(group) from \(appGroupInfoPlistKey); add it to the App Groups capability of both the app and its notification service extension")
      }
      logLock.unlock()
    }
    guard !isExtension, let supportFile, let applicationSupport else { return nil }
    return StateLocation(
      stateFile: supportFile,
      eventDirectory: applicationSupport.appendingPathComponent(eventDirectoryName, isDirectory: true),
      fileToMove: nil)
  }
}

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
public final class StateStore {
  /// What `load()` found.
  public enum LoadResult {
    /// A state was read, or made again after a corrupt file or another device's anchor.
    case loaded
    /// There's no state yet; `initialize` makes one.
    case missing
    /// The file or the anchor can't be read yet; nothing may be sent or written.
    case unavailable
  }

  private let file: URL
  private let fileToMove: URL?
  private let queue: EventQueue?
  private let readAnchor: () -> String?
  private let reportStorageError: (String) -> Void
  private let lock = NSLock()
  private var state: State?
  private let fileManager = FileManager.default

  /// - Parameters:
  ///   - readAnchor: The device anchor (`identifierForVendor`), or nil if it can't be read yet. It stays on the device.
  ///   - reportStorageError: Reports a file that couldn't be written or was set aside.
  public init(
    file: URL, fileToMove: URL? = nil, queue: EventQueue?, readAnchor: @escaping () -> String?,
    reportStorageError: @escaping (String) -> Void
  ) {
    self.file = file
    self.fileToMove = fileToMove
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
  public func load() -> LoadResult {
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
  public func read<Result>(_ block: (State) -> Result) -> Result? {
    lock.lock()
    defer { lock.unlock() }
    return state.map(block)
  }

  /// Changes the loaded state under the lock and writes it. Answers nil when
  /// none is loaded. A failed write is reported, and the change stays in memory.
  @discardableResult
  public func update<Result>(_ block: (State) throws -> Result) rethrows -> Result? {
    lock.lock()
    defer { lock.unlock() }
    guard let current = state else { return nil }
    let result = try block(current)
    save(current)
    return result
  }

  /// Like `update`, but answers nil also when the change couldn't be written,
  /// for a snapshot that must never be sent unsaved.
  public func updateSaved<Result>(_ block: (State) -> Result) -> Result? {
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
  public func updateInScope<Result>(applicationId: String, baseUrl: String, _ block: (State) -> Result) -> Result? {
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
  public func replace(_ newState: State?) {
    lock.lock()
    defer { lock.unlock() }
    state = newState
    if let newState { save(newState) } else { try? fileManager.removeItem(at: file) }
  }

  /// Reads the state file without loading it, for components that run
  /// without the brain, such as the extension. Nil when there's none or it
  /// can't be read.
  public static func peek(_ file: URL) -> State? {
    guard let data = try? Data(contentsOf: file), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return nil
    }
    return StateCodec.decode(json)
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

/// What the one-shot event reporters need to send events: an installation the
/// backend accepted, with its credentials and scope.
public struct EventCredentials: Equatable {
  public let applicationId: String
  /// The service's root URL, with a trailing slash.
  public let baseUrl: String
  public let installationId: String
  public let installationSecret: String

  public init(applicationId: String, baseUrl: String, installationId: String, installationSecret: String) {
    self.applicationId = applicationId
    self.baseUrl = baseUrl
    self.installationId = installationId
    self.installationSecret = installationSecret
  }

  /// The credentials in `state`, or nil while its installation was never accepted.
  public static func from(_ state: State?) -> EventCredentials? {
    guard let state, state.isAccepted else { return nil }
    return EventCredentials(
      applicationId: state.applicationId, baseUrl: state.baseUrl, installationId: state.installationId,
      installationSecret: state.installationSecret)
  }
}
