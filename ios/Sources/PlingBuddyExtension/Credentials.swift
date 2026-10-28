import Foundation
import Security

/// Makes an installation's credentials from the device's cryptographic random
/// source, never a general-purpose one, which could be predicted.
public enum Credentials {
  /// A random UUID version 4, lowercase; `UUID()` draws it from the system's random source.
  public static func newInstallationId() -> String { UUID().uuidString.lowercased() }

  /// 32 random bytes from `SecRandomCopyBytes` as unpadded base64url: 43 characters of `[A-Za-z0-9_-]`.
  public static func newInstallationSecret() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    precondition(status == errSecSuccess, "The system's random source failed")
    return Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
