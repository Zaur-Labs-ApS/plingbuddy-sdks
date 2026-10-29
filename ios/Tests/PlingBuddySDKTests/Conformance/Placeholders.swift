import Foundation

@testable import PlingBuddyExtension
@testable import PlingBuddySDK

/// The scenarios' `<installation N>` and `<secret N>` placeholders
/// (`spec/conformance/README.md`, *Placeholders*): fixed values in `given`,
/// bound to the first value they're compared with in `when` and `then`.
final class Placeholders {
  private static let pattern = try! NSRegularExpression(pattern: "<(installation|secret) (\\d+)>")
  private static let installationId = try! NSRegularExpression(pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
  private static let secret = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]{43}$")
  private var values: [String: String] = [:]

  /// Replaces the placeholders in a `given` string with their fixed values.
  func given(_ text: String) -> String { replace(text) { self.fixed($0) } }

  /// Replaces the placeholders in `text` with their bound values; nil when one isn't bound.
  func substitute(_ text: String) -> String? {
    var unbound = false
    let replaced = replace(text) { name in
      if let value = self.values[name] { return value }
      unbound = true
      return name
    }
    return unbound ? nil : replaced
  }

  /// Whether `actual` matches `expected`, binding a whole-value placeholder that isn't bound yet.
  func match(_ expected: String, _ actual: String?) -> Bool {
    guard let actual else { return false }
    if expected == "<any>" { return true }
    if let whole = Self.wholeMatch(expected) {
      if let bound = values[expected] { return bound == actual }
      let format = whole == "installation" ? Self.installationId : Self.secret
      guard Self.matches(format, actual), !values.values.contains(actual) else { return false }
      values[expected] = actual
      return true
    }
    if Self.pattern.firstMatch(in: expected, range: NSRange(expected.startIndex..., in: expected)) != nil {
      return substitute(expected) == actual
    }
    return expected == actual
  }

  /// Whether the JSON value `actual` matches `expected`; objects and arrays must match as a whole.
  func matches(_ expected: Any?, _ actual: Any?) -> Bool {
    switch expected {
    case nil, is NSNull:
      return actual == nil || actual is NSNull
    case let object as [String: Any]:
      guard let actualObject = actual as? [String: Any], Set(object.keys) == Set(actualObject.keys) else { return false }
      return object.allSatisfy { matches($0.value, actualObject[$0.key]) }
    case let array as [Any]:
      guard let actualArray = actual as? [Any], array.count == actualArray.count else { return false }
      return zip(array, actualArray).allSatisfy { matches($0, $1) }
    case let text as String:
      return (actual as? String).map { match(text, $0) } ?? false
    case let number as NSNumber:
      guard let actualNumber = actual as? NSNumber, Json.isBool(number) == Json.isBool(actualNumber) else { return false }
      return number.decimalValue == actualNumber.decimalValue
    default:
      return false
    }
  }

  private func fixed(_ name: String) -> String {
    if let value = values[name] { return value }
    let parts = name.dropFirst().dropLast().split(separator: " ")
    let number = Int(parts[1]) ?? 0
    let value = parts[0] == "installation"
      ? String(format: "00000000-0000-4000-8000-%012d", number)
      : String(repeating: "S", count: 40) + String(format: "%03d", number)
    values[name] = value
    return value
  }

  private func replace(_ text: String, _ replacement: (String) -> String) -> String {
    var result = text
    let matches = Self.pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
    for match in matches.reversed() {
      guard let range = Range(match.range, in: text) else { continue }
      result.replaceSubrange(range, with: replacement(String(text[range])))
    }
    return result
  }

  private static func wholeMatch(_ text: String) -> String? {
    guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      match.range == NSRange(text.startIndex..., in: text), let kind = Range(match.range(at: 1), in: text)
    else { return nil }
    return String(text[kind])
  }

  private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
    regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }
}
