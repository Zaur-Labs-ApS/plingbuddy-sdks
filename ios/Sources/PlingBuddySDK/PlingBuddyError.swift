import Foundation

/// An error the SDK reports instead of throwing, to the system log and to the
/// error listener the app set with `PlingBuddy.setErrorListener(_:)`.
///
/// It never carries a credential: no URL, installation id, secret, push token
/// or identity token.
public struct PlingBuddyError: Equatable {
  /// What went wrong, one of the codes in `spec/api.md`, for example `invalid_argument` or `unreachable`.
  public let code: String
  /// A description for developers, in English.
  public let message: String
  /// The field the error concerns, by its API name (`email`, `externalId`, ...), or nil.
  public let field: String?
  /// Whether it will pass by itself: the SDK sends again later.
  public let transient: Bool
}

/// The error codes of `spec/api.md`.
enum ErrorCode: String {
  case notInitialized = "not_initialized"
  case invalidArgument = "invalid_argument"
  case unreachable
  case serverError = "server_error"
  case accessDenied = "access_denied"
  case rateLimited = "rate_limited"
  case invalidApplication = "invalid_application"
  case fieldRefused = "field_refused"
  case externalIdRefused = "external_id_refused"
  case requestRefused = "request_refused"
  case setupError = "setup_error"
  case identitySetupError = "identity_setup_error"
  case identityMismatch = "identity_mismatch"
  case identityVerificationRequired = "identity_verification_required"
  case storageError = "storage_error"
  case permissionError = "permission_error"

  var isTransient: Bool { self == .unreachable || self == .serverError || self == .accessDenied || self == .rateLimited }
}

/// Data an app passed in that breaks a data rule; `field` is its API name.
struct InvalidArgument: Error {
  let field: String
  let message: String
}

/// A framework's provider that failed or didn't answer in time; the framework reported it already.
struct IdentityTokenRequestFailed: Error {}
