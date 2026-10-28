import Foundation

/// One value of the desired record with its dirty mark: 0 when the backend has
/// it, otherwise the counter value it was last marked with. Marks are counters,
/// not value comparisons, so marking a key again while a `PUT` is in flight
/// survives that `PUT`'s answer even when the value didn't change.
public final class RecordEntry {
  /// The value as `JSONSerialization` holds it; `NSNull` for a removed tag.
  public var value: Any
  /// 0 when the backend has the value, otherwise the counter value it was last marked with.
  public var mark: Int64

  /// Creates an entry holding `value` with the dirty mark `mark`.
  public init(value: Any, mark: Int64) {
    self.value = value
    self.mark = mark
  }

  /// Whether this is a removed tag, which the next `PUT` sends as null.
  public var isRemovedTag: Bool { value is NSNull }
}

/// What the app set for the current user: the recipient fields, metadata keys
/// and tags, each with a dirty mark (`docs/design/native-brain.md` 4.2).
public final class Record {
  /// The kinds of entries and the field names, as the state file and the dirty keys spell them.
  public static let fieldsKind = "fields"
  public static let metadataKind = "metadata"
  public static let tagsKind = "tags"
  public static let email = "email"
  public static let country = "country"
  public static let language = "language"
  public static let timezone = "timezone"
  /// The fields the device's locale can fill in, in the order they're sent.
  public static let localeFields = [country, language, timezone]

  /// `email`, `country`, `language` and `timezone`; an empty string clears one on the backend.
  public var fields: [String: RecordEntry] = [:]
  /// Metadata keys; the backend merges them, so a key is never removed.
  public var metadata: [String: RecordEntry] = [:]
  /// Tags; a removed tag holds `NSNull` until the backend has the removal.
  public var tags: [String: RecordEntry] = [:]

  /// Creates an empty record.
  public init() {}

  /// Every entry, keyed like `fields.email`, `metadata.plan` or `tags.beta`.
  public var entries: [(key: String, entry: RecordEntry)] {
    fields.map { ("\(Self.fieldsKind).\($0.key)", $0.value) }
      + metadata.map { ("\(Self.metadataKind).\($0.key)", $0.value) }
      + tags.map { ("\(Self.tagsKind).\($0.key)", $0.value) }
  }

  /// Whether any entry still has to be sent.
  public var isDirty: Bool { entries.contains { $0.entry.mark != 0 } }

  /// How many tags have a value, which the backend allows at most 100 of.
  public var tagCount: Int { tags.values.filter { !$0.isRemovedTag }.count }
}

/// What the backend accepted with the installation's last accepted `PUT`, to
/// tell whether anything has to be sent.
public struct AcceptedValues: Equatable {
  public var externalId: String?
  public var providerToken: String?
  public var appVersion: String
  public var operatingSystemVersion: String
  public var environment: String?
  /// The device properties as JSON text with sorted keys.
  public var deviceProperties: String
  /// The device locale values that `PUT` carried, by field.
  public var locale: [String: String]

  /// Creates the values a `PUT` that the backend accepted carried.
  public init(
    externalId: String?, providerToken: String?, appVersion: String, operatingSystemVersion: String,
    environment: String?, deviceProperties: String, locale: [String: String]
  ) {
    self.externalId = externalId
    self.providerToken = providerToken
    self.appVersion = appVersion
    self.operatingSystemVersion = operatingSystemVersion
    self.environment = environment
    self.deviceProperties = deviceProperties
    self.locale = locale
  }
}

/// Everything the brain persists (`docs/design/native-brain.md` 4.1): the
/// scope, the installation, the configuration, the desired state and what the
/// backend accepted. The brain's `StateStore`, in `PlingBuddySDK`, changes it
/// under its lock; the extension only reads it, through `StateFile`.
public final class State {
  /// The scope: the application and the service's root URL, with a trailing slash.
  public var applicationId: String
  public var baseUrl: String
  /// The installation's credentials, made on the device; the secret never leaves it except in requests to the service.
  public var installationId: String
  public var installationSecret: String
  /// The device the state was made on, `identifierForVendor`; it never leaves the device.
  public var anchor: String
  /// The last revision a `PUT` used.
  public var revision: Int64 = 0
  /// The configuration's foreground choice and locale switch.
  public var showNotificationsInForeground: Bool?
  public var fetchLocaleAndTimezone = false
  /// The app's user, or nil when anonymous.
  public var externalId: String?
  /// What the app set for the current user.
  public let record = Record()
  /// The device properties the app set, sent in full on every `PUT`.
  public var deviceProperties: [String: Any] = [:]
  /// The last accepted values, or nil while the installation was never accepted.
  public var accepted: AcceptedValues?
  /// The last non-nil push token the backend accepted.
  public var lastAcceptedToken: String?
  /// The last permission status read, by its wire name.
  public var lastPermission: String?
  /// The last dirty mark handed out.
  public var nextMark: Int64 = 0

  /// Creates a state for a new installation of the scope (`applicationId`, `baseUrl`), never accepted.
  public init(applicationId: String, baseUrl: String, installationId: String, installationSecret: String, anchor: String) {
    self.applicationId = applicationId
    self.baseUrl = baseUrl
    self.installationId = installationId
    self.installationSecret = installationSecret
    self.anchor = anchor
  }

  /// Whether the backend ever accepted the installation, which events need.
  public var isAccepted: Bool { accepted != nil }

}

/// Turns a `State` into the state file's JSON and back.
public enum StateCodec {
  /// The state file's schema version; a file with another is set aside as corrupt.
  public static let version = 1

  /// The state file's JSON for `state`.
  public static func encode(_ state: State) -> [String: Any] {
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

  /// Reads a state file's JSON, or nil for one this version can't read.
  public static func decode(_ json: [String: Any]) -> State? {
    guard (json["version"] as? NSNumber)?.intValue == version,
      let applicationId = json["applicationId"] as? String,
      let baseUrl = json["baseUrl"] as? String,
      let installationId = json["installationId"] as? String,
      let installationSecret = json["installationSecret"] as? String,
      let anchor = json["anchor"] as? String,
      let revision = (json["revision"] as? NSNumber)?.int64Value,
      let fetchLocaleAndTimezone = json["fetchLocaleAndTimezone"] as? Bool,
      let record = json["record"] as? [String: Any],
      let fields = record[Record.fieldsKind] as? [String: Any],
      let metadata = record[Record.metadataKind] as? [String: Any],
      let tags = record[Record.tagsKind] as? [String: Any],
      let deviceProperties = json["deviceProperties"] as? [String: Any],
      let nextMark = (json["nextMark"] as? NSNumber)?.int64Value
    else { return nil }
    let state = State(
      applicationId: applicationId, baseUrl: baseUrl, installationId: installationId,
      installationSecret: installationSecret, anchor: anchor)
    state.revision = revision
    state.showNotificationsInForeground = json["showNotificationsInForeground"] as? Bool
    state.fetchLocaleAndTimezone = fetchLocaleAndTimezone
    state.externalId = json["externalId"] as? String
    guard let decodedFields = decodeEntries(fields), let decodedMetadata = decodeEntries(metadata), let decodedTags = decodeEntries(tags) else { return nil }
    state.record.fields = decodedFields
    state.record.metadata = decodedMetadata
    state.record.tags = decodedTags
    state.deviceProperties = deviceProperties
    if let accepted = json["accepted"] as? [String: Any] {
      guard let appVersion = accepted["appVersion"] as? String,
        let operatingSystemVersion = accepted["operatingSystemVersion"] as? String,
        let acceptedProperties = accepted["deviceProperties"] as? String,
        let locale = accepted["locale"] as? [String: String]
      else { return nil }
      state.accepted = AcceptedValues(
        externalId: accepted["externalId"] as? String, providerToken: accepted["providerToken"] as? String,
        appVersion: appVersion, operatingSystemVersion: operatingSystemVersion,
        environment: accepted["environment"] as? String, deviceProperties: acceptedProperties, locale: locale)
    }
    state.lastAcceptedToken = json["lastAcceptedToken"] as? String
    state.lastPermission = json["lastPermission"] as? String
    state.nextMark = nextMark
    return state
  }

  private static func encode(_ entries: [String: RecordEntry]) -> [String: Any] {
    entries.mapValues { ["value": $0.value, "mark": $0.mark] as [String: Any] }
  }

  private static func decodeEntries(_ json: [String: Any]) -> [String: RecordEntry]? {
    var entries: [String: RecordEntry] = [:]
    for (key, value) in json {
      guard let entry = value as? [String: Any], let stored = entry["value"], let mark = (entry["mark"] as? NSNumber)?.int64Value else {
        return nil
      }
      entries[key] = RecordEntry(value: stored, mark: mark)
    }
    return entries
  }
}
