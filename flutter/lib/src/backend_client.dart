import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:notification_backend/src/common.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';

/// Which of the backend's rate limits a request counts against. A 429 pauses
/// only the requests of its own budget.
enum RequestBudget {
  /// Registering and updating recipients and subscriptions.
  registration,

  /// Sending notification and device events.
  events,
}

/// Sends the SDK's JSON requests to the backend over one [http.Client], with
/// a per-request timeout and a few retries for transient failures.
///
/// A request is retried after a 503 (the backend didn't take it), and, if it
/// is idempotent, also after a network error, a timeout, a 502 or a 504.
/// Those may mean the backend received the request and handled it anyway, so
/// repeating a non-idempotent one could create a second record.
///
/// A 429 (rate limited) isn't retried here, since the backend asks for a wait
/// far longer than [retryDelays]. Instead it pauses the request's
/// [RequestBudget] for the `Retry-After` it gave: until then, requests of that
/// budget fail at once with a rate-limited [NotificationBackendException],
/// without being sent.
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

  /// The budgets a 429 paused. A budget is paused while its timer is active;
  /// a timer rather than comparing [DateTime.now] with `until`, so tests can
  /// move it forward with `fake_async`. `until` only says how long is left.
  final Map<RequestBudget, ({DateTime until, Timer timer})> _pauses = {};

  /// How long one attempt may take before it counts as failed.
  final Duration timeout;

  /// How long to wait before each retry; its length is the number of retries.
  final List<Duration> retryDelays;

  /// Sends [payload] as JSON with [method] (`POST` or `PUT`) to [url] and
  /// returns the response once the backend accepted it.
  ///
  /// [idempotent] says whether sending the request twice has the same effect
  /// as sending it once, which decides what is retried (see [BackendClient]).
  /// [budget] is the rate limit it counts against.
  /// Throws a [NotificationBackendException] when the last attempt fails, or
  /// at once, with nothing sent, while [budget] is paused after a 429.
  Future<http.Response> send(
    String method,
    Uri url,
    Map<String, Object?> payload, {
    required bool idempotent,
    RequestBudget budget = RequestBudget.registration,
  }) async {
    final body = jsonEncode(payload);
    for (var attempt = 0;; attempt++) {
      _throwIfPaused(budget);
      try {
        return await checkedResponse(_request(method, url, body));
      } on NotificationBackendException catch (error) {
        if (error.isRateLimited) _pause(budget, error.retryAfter ?? defaultRetryAfter);
        if (attempt >= retryDelays.length || !_isRetryable(error, idempotent: idempotent)) rethrow;
        await Future<void>.delayed(retryDelays[attempt]);
      }
    }
  }

  /// Closes the underlying `http.Client` if this client created it, and ends
  /// the pauses.
  void close() {
    for (final pause in _pauses.values) {
      pause.timer.cancel();
    }
    _pauses.clear();
    if (_ownsHttpClient) _httpClient.close();
  }

  void _throwIfPaused(RequestBudget budget) {
    final pause = _pauses[budget];
    if (pause == null || !pause.timer.isActive) return;
    final remaining = pause.until.difference(DateTime.now());
    // At least a second, like a Retry-After of 0: timers are only as precise
    // as milliseconds, so a wait of microseconds would fire before the pause
    // ends and fail again for nothing.
    const shortestWait = Duration(seconds: 1);
    throw NotificationBackendException(
      'Waiting for the backend\'s rate limit to pass; nothing was sent',
      statusCode: 429,
      retryAfter: remaining > shortestWait ? remaining : shortestWait,
    );
  }

  /// Pauses [budget] for [wait], unless it's already paused for longer: two
  /// requests that got a 429 shouldn't shorten each other's wait.
  void _pause(RequestBudget budget, Duration wait) {
    final until = DateTime.now().add(wait);
    final current = _pauses[budget];
    if (current != null && current.timer.isActive && !until.isAfter(current.until)) return;
    current?.timer.cancel();
    _pauses[budget] = (until: until, timer: Timer(wait, () {}));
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
