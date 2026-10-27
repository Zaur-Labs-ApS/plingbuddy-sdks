/// Thrown when the notification backend can't be reached, refuses a request,
/// or answers in a way the SDK doesn't understand.
///
/// [statusCode] is null when no answer arrived at all (no network, connection
/// refused). For refused requests, [errors] holds the backend's JSON error
/// body, keyed by the field it complains about, for example
/// `{"recipient_id": ["Recipient not found."]}` or
/// `{"provider_token": "Provider token is invalid."}`.
///
/// A rate-limited request ([isRateLimited], HTTP 429) carries [retryAfter],
/// how long the backend asked to wait before sending again.
class NotificationBackendException implements Exception {
  /// Creates an exception with a human-readable [message], the HTTP
  /// [statusCode] if a response arrived, the decoded JSON [errors] body if it
  /// had one, the underlying [cause] if another error triggered it, and for a
  /// rate-limited request the [retryAfter] the backend asked for.
  const NotificationBackendException(
    this.message, {
    this.statusCode,
    this.errors = const {},
    this.cause,
    this.retryAfter,
  });

  /// What went wrong, for logs.
  final String message;

  /// The HTTP status of the answer, or null if the backend couldn't be reached.
  final int? statusCode;

  /// The backend's JSON error body, or empty if it sent none or not a JSON object.
  final Map<String, Object?> errors;

  /// The error that caused this one, such as an `http.ClientException`.
  final Object? cause;

  /// How long to wait before sending again, for a rate-limited request;
  /// otherwise null.
  final Duration? retryAfter;

  /// Whether the backend didn't know the record or application (HTTP 404).
  bool get isNotFound => statusCode == 404;

  /// Whether the backend refused the request because too many were sent
  /// (HTTP 429). Nothing in it was stored; send it again after [retryAfter].
  bool get isRateLimited => statusCode == 429;

  /// Whether the application id isn't known to the backend. This is a
  /// configuration error in the app, so retrying won't help.
  bool get isInvalidApplication => hasErrorFor('application_id');

  /// Whether the backend refused the request because of [field], for example
  /// `recipient_id`, `provider_token` or `application_id`.
  bool hasErrorFor(String field) => errors.containsKey(field);

  /// The backend's machine-readable `error_code`, such as `does_already_exist`,
  /// or null if it sent none.
  String? get errorCode {
    final errorCode = errors['error_code'];
    return errorCode is String ? errorCode : null;
  }

  @override
  String toString() {
    final status = statusCode == null ? '' : ' (HTTP $statusCode)';
    final details = errors.isEmpty ? '' : ': $errors';
    final wait = retryAfter == null ? '' : ' (retry after ${retryAfter!.inSeconds} s)';
    return 'NotificationBackendException$status: $message$details$wait';
  }
}
