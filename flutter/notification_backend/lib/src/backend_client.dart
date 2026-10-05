import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:notification_backend/src/common.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';

/// Sends the SDK's JSON requests to the backend over one [http.Client], with
/// a per-request timeout and a few retries for transient failures.
///
/// A request is retried after a 503 (the backend didn't take it), and, if it
/// is idempotent, also after a network error, a timeout, a 502 or a 504.
/// Those may mean the backend received the request and handled it anyway, so
/// repeating a non-idempotent one could create a second record.
class BackendClient {
  /// Creates a client sending over [httpClient], or over a new `http.Client()`
  /// it owns and closes in [close] if none is given.
  ///
  /// Each attempt fails after [timeout]. A failed attempt is retried once per
  /// entry in [retryDelays], waiting that long first.
  BackendClient({
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
    this.retryDelays = const [Duration(milliseconds: 500), Duration(seconds: 2)],
  })  : _httpClient = httpClient ?? http.Client(),
        _ownsHttpClient = httpClient == null;

  final http.Client _httpClient;
  final bool _ownsHttpClient;

  /// How long one attempt may take before it counts as failed.
  final Duration timeout;

  /// How long to wait before each retry; its length is the number of retries.
  final List<Duration> retryDelays;

  /// Sends [payload] as JSON with [method] (`POST` or `PUT`) to [url] and
  /// returns the response once the backend accepted it.
  ///
  /// [idempotent] says whether sending the request twice has the same effect
  /// as sending it once, which decides what is retried (see [BackendClient]).
  /// Throws a [NotificationBackendException] when the last attempt fails.
  Future<http.Response> send(String method, Uri url, Map<String, Object?> payload, {required bool idempotent}) async {
    final body = jsonEncode(payload);
    for (var attempt = 0;; attempt++) {
      try {
        return await checkedResponse(_request(method, url, body));
      } on NotificationBackendException catch (error) {
        if (attempt >= retryDelays.length || !_isRetryable(error, idempotent: idempotent)) rethrow;
        await Future<void>.delayed(retryDelays[attempt]);
      }
    }
  }

  /// Closes the underlying `http.Client` if this client created it.
  void close() {
    if (_ownsHttpClient) _httpClient.close();
  }

  Future<http.Response> _request(String method, Uri url, String body) {
    final request = switch (method) {
      'POST' => _httpClient.post(url, headers: jsonHeaders, body: body),
      'PUT' => _httpClient.put(url, headers: jsonHeaders, body: body),
      _ => throw ArgumentError.value(method, 'method', 'must be POST or PUT'),
    };
    return request.timeout(timeout);
  }

  bool _isRetryable(NotificationBackendException error, {required bool idempotent}) {
    return switch (error.statusCode) {
      503 => true,
      null || 502 || 504 => idempotent,
      _ => false,
    };
  }
}
