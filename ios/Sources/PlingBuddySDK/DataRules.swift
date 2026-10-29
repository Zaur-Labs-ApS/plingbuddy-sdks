import Foundation
import PlingBuddyExtension

/// The checks the app's data gets when it's passed in (`spec/api.md`, *Data
/// rules*). Each throws `InvalidArgument` naming the field, so nothing of a
/// call that breaks a rule is stored. Lengths are counted in code points, as
/// the backend counts them.
enum DataRules {
  static let maxTags = 100
  private static let maxExternalIdLength = 255
  private static let maxEmailLength = 254
  private static let maxTagKeyLength = 64
  private static let maxTagValueLength = 255
  // Tag numbers past 15 digits before the point can't be compared as numbers on the backend.
  private static let tagNumberLimit = 1e15
  // \A and \z match the whole value: $ would also match before a final newline.
  private static let emailPattern = try! NSRegularExpression(pattern: #"\A[^\s@]+@[^\s@]+\.[^\s@]+\z"#)

  static func applicationId(_ applicationId: String) throws -> String {
    guard !applicationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw InvalidArgument(field: "applicationId", message: "The application id is blank")
    }
    return applicationId
  }

  /// Returns `baseUrl` with a trailing slash, so endpoints resolved relative to
  /// it keep a path prefix. Only `https`, or `http` for a local development
  /// backend: the installation secret and identity tokens go with every
  /// request and must never cross the internet in cleartext.
  static func baseUrl(_ baseUrl: String) throws -> String {
    guard let components = URLComponents(string: baseUrl), let host = components.host, !host.isEmpty,
      components.query == nil, components.fragment == nil
    else {
      throw InvalidArgument(field: "baseUrl", message: "The base URL must be an absolute URL with a host, without a query")
    }
    let scheme = components.scheme?.lowercased()
    guard scheme == "https" || (scheme == "http" && isLocalDevelopmentHost(host)) else {
      throw InvalidArgument(field: "baseUrl", message: "The base URL must use https; http is only allowed for a local development backend")
    }
    return baseUrl.hasSuffix("/") ? baseUrl : baseUrl + "/"
  }

  static func externalId(_ externalId: String) throws -> String {
    guard (1...maxExternalIdLength).contains(externalId.codePointCount) else {
      throw InvalidArgument(field: "externalId", message: "The external id must be 1 to \(maxExternalIdLength) characters")
    }
    guard !externalId.contains("\u{0}") else { throw InvalidArgument(field: "externalId", message: "The external id contains a NUL character") }
    guard externalId.trimmingCharacters(in: .whitespacesAndNewlines) == externalId else {
      throw InvalidArgument(field: "externalId", message: "The external id starts or ends with whitespace, which the service would trim")
    }
    return externalId
  }

  /// An identity token goes in a header, so it must be printable ASCII without spaces.
  static func identityToken(_ token: String) throws -> String {
    guard !token.isEmpty, token.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else {
      throw InvalidArgument(field: "identityToken", message: "The identity token must be printable ASCII without spaces")
    }
    return token
  }

  static func email(_ email: String) throws -> String {
    guard !email.isEmpty else { return email }
    let range = NSRange(email.startIndex..., in: email)
    guard email.codePointCount <= maxEmailLength, emailPattern.firstMatch(in: email, range: range) != nil else {
      throw InvalidArgument(field: "email", message: "The email address isn't valid")
    }
    return email
  }

  /// Returns `country` upper-cased, the only form the backend takes.
  static func country(_ country: String) throws -> String {
    guard !country.isEmpty else { return country }
    guard country.count == 2, country.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("a"..."z").contains($0) }) else {
      throw InvalidArgument(field: "country", message: "The country must be a two-letter ISO 3166-1 code")
    }
    return country.uppercased()
  }

  static func text(_ field: String, _ value: String) throws -> String {
    guard !value.contains("\u{0}") else { throw InvalidArgument(field: field, message: "The \(field) contains a NUL character") }
    return value
  }

  /// Returns `value` if it's a JSON object with no NUL, NaN or infinity at any depth.
  static func jsonObject(_ field: String, _ value: [String: Any]) throws -> [String: Any] {
    guard Json.isValid(value) else { throw InvalidArgument(field: field, message: "The \(field) aren't JSON") }
    guard !Json.containsNul(value) else { throw InvalidArgument(field: field, message: "The \(field) contain a NUL character") }
    return value
  }

  /// Returns the tags after checking each key and value.
  static func tags(_ tags: [String: Any]) throws -> [String: Any] {
    for (key, value) in tags {
      guard (1...maxTagKeyLength).contains(key.codePointCount), !key.contains("\u{0}") else {
        throw InvalidArgument(field: "tags", message: "A tag key must be 1 to \(maxTagKeyLength) characters, without NUL")
      }
      switch value {
      case let text as String:
        guard text.codePointCount <= maxTagValueLength, !text.contains("\u{0}") else {
          throw InvalidArgument(field: "tags", message: "The value of tag '\(key)' must be at most \(maxTagValueLength) characters, without NUL")
        }
      case is Bool where isBool(value):
        break
      case let number as NSNumber:
        guard number.doubleValue.isFinite, abs(number.doubleValue) < tagNumberLimit else {
          throw InvalidArgument(field: "tags", message: "The value of tag '\(key)' is too long a number; send it as text")
        }
      default:
        throw InvalidArgument(field: "tags", message: "The value of tag '\(key)' must be text, a number or true/false")
      }
    }
    return tags
  }

  /// Checks tag keys for `removeTags`, by the same rules as `tags`.
  static func tagKeys(_ keys: [String]) throws -> [String] {
    _ = try tags(Dictionary(keys.map { ($0, "" as Any) }, uniquingKeysWith: { first, _ in first }))
    return keys
  }

  /// Whether `value` is a boolean: a Swift `Bool` or a boolean `NSNumber`, not a number that happens to be 0 or 1.
  static func isBool(_ value: Any) -> Bool {
    if value is NSNumber { return Json.isBool(value) }
    return value is Bool
  }

  private static func isLocalDevelopmentHost(_ host: String) -> Bool {
    let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
    if bare == "localhost" || bare == "::1" { return true }
    let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return false }
    let octets = parts.compactMap { part -> Int? in
      guard (1...3).contains(part.count), part.allSatisfy(\.isNumber), let octet = Int(part), octet <= 255 else { return nil }
      return octet
    }
    guard octets.count == 4 else { return false }
    let (first, second) = (octets[0], octets[1])
    return first == 127 || first == 10 || (first == 172 && (16...31).contains(second)) || (first == 192 && second == 168)
  }
}
