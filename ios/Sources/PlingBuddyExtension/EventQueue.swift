import Foundation

/// The backend endpoint an event is sent to: `events/<rawValue>/`.
public enum EventEndpoint: String {
  case notifications
  case devices
}

/// An event waiting in the `EventQueue`.
public struct QueuedEvent {
  /// The event's file name, which `EventQueue.remove(_:)` takes.
  public let name: String
  public let endpoint: EventEndpoint
  /// The installation the event happened under, or nil if the device had no accepted installation yet.
  public let installationId: String?
  /// The event as the backend takes it, e.g. `event_type` and `occurred_at`.
  public let event: [String: Any]
}

/// Keeps events on disk until they're sent, one JSON file per event.
///
/// With an App Group, the files are in its container, so the app and its
/// Notification Service Extension, two processes, share one queue. A file is
/// written under a temporary name and then renamed, which is atomic, so
/// readers see a whole event or none. Adding never rewrites a shared file, so
/// both processes can add and remove at the same time without a lock (a file
/// lock held while iOS suspends the app gets it killed) and without losing
/// each other's events. Two senders may then send the same event, which the
/// backend allows.
///
/// File names start with the creation time, so sorting them sorts the events
/// oldest first. Ages come from the names too, never from file dates, which
/// Apple counts as a required-reason API. The directory is excluded from
/// backups, so a restored device doesn't send another device's events.
public final class EventQueue {
  public static let defaultCapacity = 1000
  public static let defaultMaxAge: TimeInterval = 30 * 24 * 60 * 60
  static let staleTemporaryFileAge: TimeInterval = 60

  private static let eventSuffix = ".json"
  private static let temporarySuffix = ".tmp"
  private static let timestampLength = 13
  private static let uuidLength = 36

  // Writable while the device is locked, once it was unlocked after booting:
  // pushes often arrive in a pocket.
  private static let fileProtection = FileProtectionType.completeUntilFirstUserAuthentication

  private let directory: URL
  private let capacity: Int
  private let maxAge: TimeInterval
  private let clock: () -> Date
  private let fileManager = FileManager.default

  /// Creates a queue keeping its files in `directory`, at most `capacity` of
  /// them, dropping events older than `maxAge`. Tests pass their own `clock`.
  public init(
    directory: URL,
    capacity: Int = defaultCapacity,
    maxAge: TimeInterval = defaultMaxAge,
    clock: @escaping () -> Date = Date.init
  ) {
    self.directory = directory
    self.capacity = capacity
    self.maxAge = maxAge
    self.clock = clock
  }

  /// The queue at `location`: in the App Group's container when the app has
  /// one, shared by the app and its extension, otherwise in Application Support.
  public static func at(_ location: StateLocation) -> EventQueue {
    EventQueue(directory: location.eventDirectory)
  }

  /// Deletes every queued event, stamped or not, for example when the state
  /// file came from another device and the device can't tell its own events.
  public func clear() {
    for url in listFiles() { try? fileManager.removeItem(at: url) }
  }

  /// Moves the events queued in `otherDirectory` into this queue, keeping
  /// their names, so their order and age stay: the queue in Application
  /// Support moves into the App Group the app now has. The oldest events past
  /// the capacity are dropped, as for an add.
  public func takeEvents(from otherDirectory: URL) {
    let names = ((try? fileManager.contentsOfDirectory(at: otherDirectory, includingPropertiesForKeys: nil)) ?? [])
      .map(\.lastPathComponent).filter(Self.isEventName)
    guard !names.isEmpty else { return }
    do {
      try createDirectory()
    } catch {
      NSLog("plingbuddy: could not move the queued events into the App Group")
      return
    }
    for name in names {
      let source = otherDirectory.appendingPathComponent(name)
      if (try? fileManager.moveItem(at: source, to: directory.appendingPathComponent(name))) == nil {
        // Already here, which can only be the same event.
        try? fileManager.removeItem(at: source)
      }
    }
    dropOldestPastCapacity()
  }

  /// Stores `event` for `endpoint`, stamped with `installationId`, and drops
  /// the oldest events past the capacity. Returns the event's name, or nil if
  /// it couldn't be stored.
  @discardableResult
  public func add(endpoint: EventEndpoint, installationId: String?, event: [String: Any]) -> String? {
    let body: [String: Any] = [
      "endpoint": endpoint.rawValue,
      "installation_id": installationId ?? NSNull(),
      "event": event,
    ]
    let createdAt = Int64((clock().timeIntervalSince1970 * 1000).rounded(.down))
    let name =
      String(format: "%013lld", createdAt) + "-" + UUID().uuidString.lowercased() + Self.eventSuffix
    let temporaryURL = directory.appendingPathComponent(name + Self.temporarySuffix)
    do {
      guard JSONSerialization.isValidJSONObject(body) else {
        NSLog("plingbuddy: not queueing an event that isn't valid JSON")
        return nil
      }
      let data = try JSONSerialization.data(withJSONObject: body)
      try createDirectory()
      try data.write(to: temporaryURL, options: [.completeFileProtectionUntilFirstUserAuthentication])
      // On disk before the rename, so a power loss can't leave an event file
      // with nothing in it.
      let handle = try FileHandle(forWritingTo: temporaryURL)
      try handle.synchronize()
      try handle.close()
      try fileManager.moveItem(at: temporaryURL, to: directory.appendingPathComponent(name))
    } catch {
      NSLog("plingbuddy: could not queue an event: %@", String(describing: error))
      try? fileManager.removeItem(at: temporaryURL)
      return nil
    }
    dropOldestPastCapacity()
    return name
  }

  /// Returns the queued events, oldest first. Events older than the maximum
  /// age, unreadable files and temporary files left by a crash are deleted.
  public func pending() -> [QueuedEvent] {
    let now = clock()
    var events: [QueuedEvent] = []
    for url in listFiles().sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      let name = url.lastPathComponent
      if name.hasSuffix(Self.temporarySuffix) {
        // A fresh one may still be being written by the other process.
        let createdAt = Self.createdAt(String(name.dropLast(Self.temporarySuffix.count)))
        if createdAt.map({ now.timeIntervalSince($0) > Self.staleTemporaryFileAge }) ?? true {
          try? fileManager.removeItem(at: url)
        }
        continue
      }
      guard let createdAt = Self.createdAt(name), now.timeIntervalSince(createdAt) <= maxAge else {
        try? fileManager.removeItem(at: url)
        continue
      }
      if let event = read(url) {
        events.append(event)
      }
    }
    return events
  }

  /// Deletes the events called `names`, for example once they're sent. A name
  /// that isn't an event's, or whose event is already gone, is ignored.
  public func remove(_ names: [String]) {
    // The names come from the queue's own listing, but only plain event names may reach the file
    // system, never a path such as `../Preferences/...`.
    for name in names where Self.isEventName(name) {
      try? fileManager.removeItem(at: directory.appendingPathComponent(name))
    }
  }

  private func dropOldestPastCapacity() {
    let eventNames = listFiles().map(\.lastPathComponent).filter(Self.isEventName).sorted()
    for name in eventNames.prefix(max(eventNames.count - capacity, 0)) {
      try? fileManager.removeItem(at: directory.appendingPathComponent(name))
    }
  }

  private func createDirectory() throws {
    guard !fileManager.fileExists(atPath: directory.path) else { return }
    try fileManager.createDirectory(
      at: directory,
      withIntermediateDirectories: true,
      attributes: [.protectionKey: Self.fileProtection]
    )
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var excludedDirectory = directory
    try? excludedDirectory.setResourceValues(values)
  }

  private func listFiles() -> [URL] {
    (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
  }

  /// Reads the event at `url`, deleting it if it's unreadable; nil if it's
  /// gone or unreadable.
  private func read(_ url: URL) -> QueuedEvent? {
    // Most likely removed by the other process after it was listed.
    guard let data = try? Data(contentsOf: url) else { return nil }
    guard
      let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let endpoint = (body["endpoint"] as? String).flatMap(EventEndpoint.init(rawValue:)),
      let event = body["event"] as? [String: Any]
    else {
      NSLog("plingbuddy: discarding an unreadable queued event")
      try? fileManager.removeItem(at: url)
      return nil
    }
    return QueuedEvent(
      name: url.lastPathComponent,
      endpoint: endpoint,
      installationId: body["installation_id"] as? String,
      event: event
    )
  }

  /// Whether `name` is an event file's: 13 digits, `-`, a lowercase UUID, `.json`.
  static func isEventName(_ name: String) -> Bool {
    guard name.hasSuffix(eventSuffix) else { return false }
    let characters = Array(name.dropLast(eventSuffix.count))
    guard characters.count == timestampLength + 1 + uuidLength, characters[timestampLength] == "-" else {
      return false
    }
    let timestamp = characters[..<timestampLength]
    let uuid = characters[(timestampLength + 1)...]
    return timestamp.allSatisfy { $0.isASCII && $0.isNumber }
      && uuid.allSatisfy { $0 == "-" || ($0.isASCII && $0.isHexDigit && !$0.isUppercase) }
  }

  private static func createdAt(_ name: String) -> Date? {
    guard isEventName(name), let millis = Int64(name.prefix(timestampLength)) else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
  }
}
