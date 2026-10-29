import Foundation
import Security

/// Makes an installation's credentials from the device's cryptographic random
/// source, never a general-purpose one, which could be predicted.
enum Credentials {
  /// A random UUID version 4, lowercase; `UUID()` draws it from the system's random source.
  static func newInstallationId() -> String { UUID().uuidString.lowercased() }

  /// 32 random bytes from `SecRandomCopyBytes` as unpadded base64url: 43 characters of `[A-Za-z0-9_-]`.
  static func newInstallationSecret() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
      // Never crash the app: SystemRandomNumberGenerator is also cryptographically secure on Apple platforms.
      var generator = SystemRandomNumberGenerator()
      bytes = (0..<bytes.count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }
    return Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
