import Foundation
import PlingBuddyExtension

// The desired-state rules of `docs/internal/design/native-brain.md` 4.2. They live in the
// SDK, not the extension module, which only reads the state.

extension Record {
  /// The fields the device's locale can fill in, in the order they're sent.
  static let localeFields = [country, language, timezone]

  /// The fields only the app sets, sent as stored when dirty.
  static let appFields = [email, notificationPreference]

  /// A recipient field's name in the public API, which errors report; the backend's name for the others.
  static func apiName(_ field: String) -> String { field == notificationPreference ? "notificationPreference" : field }

  /// Every entry, keyed like `fields.email`, `metadata.plan` or `tags.beta`.
  var entries: [(key: String, entry: RecordEntry)] {
    fields.map { ("\(Self.fieldsKind).\($0.key)", $0.value) }
      + metadata.map { ("\(Self.metadataKind).\($0.key)", $0.value) }
      + tags.map { ("\(Self.tagsKind).\($0.key)", $0.value) }
  }

  /// Whether any entry still has to be sent.
  var isDirty: Bool { entries.contains { $0.entry.mark != 0 } }

  /// How many tags have a value, which the backend allows at most 100 of.
  var tagCount: Int { tags.values.filter { !$0.isRemovedTag }.count }

  /// Forgets every entry, because they belonged to a user who's gone.
  func clear() {
    fields.removeAll()
    metadata.removeAll()
    tags.removeAll()
  }

  /// Clears the marks that still have the value they had in `carried`, and forgets removed tags once the backend has them.
  func accept(_ carried: [String: Int64]) {
    for (key, entry) in entries where carried[key] == entry.mark {
      entry.mark = 0
    }
    tags = tags.filter { !($0.value.isRemovedTag && $0.value.mark == 0) }
  }
}

extension State {
  /// The next dirty mark: a counter, so marking a key again is never mistaken for an unchanged one.
  func newMark() -> Int64 {
    nextMark += 1
    return nextMark
  }

  /// Gives the device a new installation that the backend never accepted,
  /// keeping the desired state but marking the whole record dirty, since the
  /// backend's recipient may not have it.
  func startNewInstallation() {
    installationId = Credentials.newInstallationId()
    installationSecret = Credentials.newInstallationSecret()
    revision = 0
    accepted = nil
    putUnconfirmed = false
    // The new installation's first reading is reported, like a device's first.
    lastPermission = nil
    markWholeRecordDirty()
  }

  /// Whether the app gave the state something to send: a user, a change to the record or device properties.
  var hasAppData: Bool { externalId != nil || record.isDirty || !deviceProperties.isEmpty }

  /// The backend deleted the recipient: forgets everything held for the user.
  /// A new installation that waits for the next foreground, no accepted
  /// values, anonymous, an empty record and no device properties.
  func forgetDeletedUser() {
    installationId = Credentials.newInstallationId()
    installationSecret = Credentials.newInstallationSecret()
    revision = 0
    accepted = nil
    putUnconfirmed = false
    lastAcceptedToken = nil
    lastPermission = nil
    externalId = nil
    record.clear()
    deviceProperties = [:]
    deletion = nil
    awaitingForeground = true
  }

  /// Marks every entry dirty, for a recipient on the backend that may not have the record.
  func markWholeRecordDirty() {
    let mark = newMark()
    for (_, entry) in record.entries { entry.mark = mark }
  }

  /// The app's user becomes `newExternalId`, as for `login`: from anonymous the
  /// whole record is marked dirty, because the device may move to a recipient
  /// that lacks it, except the notification preference, which is dropped so an
  /// existing user keeps theirs; from another user the record is cleared,
  /// because it belonged to that user.
  func logIn(_ newExternalId: String) {
    let previous = externalId
    guard previous != newExternalId else { return }
    externalId = newExternalId
    if previous == nil {
      // An existing user keeps the preference the backend has for them, not the anonymous device's.
      record.fields[Record.notificationPreference] = nil
      markWholeRecordDirty()
    } else {
      record.clear()
    }
  }

  /// No user any more. Returns false when the device was anonymous already, which changes nothing.
  @discardableResult
  func logOut() -> Bool {
    guard externalId != nil else { return false }
    externalId = nil
    record.clear()
    return true
  }

  /// Sets the recipient fields that aren't nil. With `onlyChanged`, as for
  /// `initialize`, a field whose value equals the record's isn't marked, so
  /// data passed at every launch is sent once.
  func setRecipientData(fields: [String: String], metadata: [String: Any]?, onlyChanged: Bool) {
    let mark = newMark()
    for (field, value) in fields { setEntry(in: &record.fields, key: field, value: value, mark: mark, onlyChanged: onlyChanged) }
    for (key, value) in metadata ?? [:] { setEntry(in: &record.metadata, key: key, value: value, mark: mark, onlyChanged: onlyChanged) }
  }

  /// Sets `tags`, always marking them, or answers false without changing
  /// anything if the record would hold more than 100 tags with a value.
  func setTags(_ tags: [String: Any]) -> Bool {
    let newKeys = tags.keys.filter { record.tags[$0].map { $0.isRemovedTag } ?? true }.count
    guard record.tagCount + newKeys <= 100 else { return false }
    let mark = newMark()
    for (key, value) in tags { record.tags[key] = RecordEntry(value: value, mark: mark) }
    return true
  }

  /// Marks `keys` as removed tags, sent as null with the next `PUT`.
  func removeTags(_ keys: [String]) {
    let mark = newMark()
    for key in keys { record.tags[key] = RecordEntry(value: NSNull(), mark: mark) }
  }

  private func setEntry(in entries: inout [String: RecordEntry], key: String, value: Any, mark: Int64, onlyChanged: Bool) {
    if onlyChanged, let existing = entries[key], Json.equal(existing.value, value) { return }
    entries[key] = RecordEntry(value: value, mark: mark)
  }
}
