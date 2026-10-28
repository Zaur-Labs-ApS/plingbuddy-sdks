import Foundation

/// Helpers for JSON values as `JSONSerialization` makes them: dictionaries,
/// arrays, strings, `NSNumber`s (booleans included) and `NSNull`. Public
/// because the SDK module uses them; apps don't.
public enum Json {
  /// Whether `value` is a JSON boolean rather than a number; both are `NSNumber`s.
  public static func isBool(_ value: Any) -> Bool {
    guard let number = value as? NSNumber else { return false }
    return CFGetTypeID(number) == CFBooleanGetTypeID()
  }

  /// The JSON text of `value`, scalars included, with sorted keys, so equal
  /// values always give equal text.
  public static func text(_ value: Any?) -> String {
    let wrapped: [Any] = [value ?? NSNull()]
    guard let data = try? JSONSerialization.data(withJSONObject: wrapped, options: [.sortedKeys, .fragmentsAllowed]),
      let text = String(data: data, encoding: .utf8)
    else { return "" }
    return String(text.dropFirst().dropLast())
  }

  /// Whether two JSON values encode to the same text.
  public static func equal(_ first: Any?, _ second: Any?) -> Bool { text(first) == text(second) }

  /// Parses `text` as a JSON object, or nil.
  public static func object(from text: String) -> [String: Any]? {
    guard let data = text.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  /// The JSON text of an object.
  public static func objectText(_ object: [String: Any]) -> String { text(object) }

  /// Whether a NUL character appears in any key or string of `value`, at any depth.
  public static func containsNul(_ value: Any?) -> Bool {
    switch value {
    case let string as String: return string.contains("\u{0}")
    case let object as [String: Any]: return object.contains { $0.key.contains("\u{0}") || containsNul($0.value) }
    case let array as [Any]: return array.contains { containsNul($0) }
    default: return false
    }
  }

  /// Whether `value` holds only what JSON can: no NaN or infinity, string keys, JSON types.
  public static func isValid(_ value: Any) -> Bool {
    JSONSerialization.isValidJSONObject([value])
  }
}

/// Counts and cuts in Unicode code points, as the backend counts them.
public extension String {
  var codePointCount: Int { unicodeScalars.count }

  func cut(toCodePoints maximum: Int) -> String {
    guard unicodeScalars.count > maximum else { return self }
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: unicodeScalars.prefix(maximum))
    return String(scalars)
  }
}
