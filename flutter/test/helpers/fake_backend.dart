import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notification_backend/src/backend_client.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// A request the SDK sent to the backend, with its JSON body decoded.
class RecordedRequest {
  RecordedRequest(this.method, this.url, this.headers, this.body);

  final String method;
  final Uri url;
  final Map<String, String> headers;
  final Map body;

  String get path => url.path;
}

/// Stands in for the notification backend: records every request and answers
/// like the real one, `register/` with the configured UUIDs and status (201
/// for new records, 200 for existing ones) and `update_info/` with an empty 204.
/// Like the backend, it refuses a subscription register with a 400 keyed
/// `environment` unless an Apple one has `sandbox` or `production` and any
/// other has none.
///
/// Both events endpoints answer 204, or like the backend a 400 keyed
/// `subscription_id` for a subscription in [unknownSubscriptionIds], and a 400
/// keyed `events` for an empty batch, one over 100, or a malformed event.
///
/// [answer] overrides the answer for matching requests, e.g. to return an
/// error or throw a network error.
class FakeBackend {
  FakeBackend({
    this.recipientUuid = 'recipient-uuid',
    this.subscriptionUuid = 'subscription-uuid',
    this.registerStatus = 201,
  });

  String recipientUuid;
  String subscriptionUuid;
  int registerStatus;

  /// Subscriptions the events endpoints answer "Subscription not found." for.
  final Set<String> unknownSubscriptionIds = {};
  final List<RecordedRequest> requests = [];
  final List<_Answer> _answers = [];

  late final http.Client client = MockClient((request) async {
    requests.add(RecordedRequest(
      request.method,
      request.url,
      request.headers,
      jsonDecode(request.body) as Map,
    ));

    for (final answer in _answers.reversed) {
      if (answer.method == request.method && request.url.path.endsWith(answer.pathSuffix)) {
        final remaining = answer.remaining;
        if (remaining != null) {
          answer.remaining = remaining - 1;
          if (remaining == 1) _answers.remove(answer);
        }
        return answer.respond();
      }
    }

    if (request.url.path.endsWith('/recipients/register/')) {
      return json(registerStatus, {'uuid': recipientUuid});
    }
    if (request.url.path.endsWith('/subscriptions/register/')) {
      final body = requests.last.body;
      final environment = body['environment'] as String? ?? '';
      final validEnvironment =
          body['provider'] == 'apple' ? const {'sandbox', 'production'}.contains(environment) : environment.isEmpty;
      if (!validEnvironment) {
        return json(400, {'environment': ['An Apple subscription needs a valid environment, and no other has one.']});
      }
      return json(registerStatus, {'uuid': subscriptionUuid});
    }
    if (request.url.path.endsWith('/events/notifications/') || request.url.path.endsWith('/events/devices/')) {
      return _answerEvents(requests.last.body, notifications: request.url.path.endsWith('/events/notifications/'));
    }
    return http.Response('', 204);
  });

  http.Response _answerEvents(Map body, {required bool notifications}) {
    final subscriptionId = body['subscription_id'];
    if (subscriptionId is! String || subscriptionId.isEmpty || unknownSubscriptionIds.contains(subscriptionId)) {
      return json(400, {'subscription_id': ['Subscription not found.']});
    }
    final events = body['events'];
    final requiredFields = notifications ? const ['notification_id', 'event_type', 'occurred_at'] : const ['event_type', 'occurred_at'];
    final wellFormed = events is List &&
        events.isNotEmpty &&
        events.length <= 100 &&
        events.every((event) => event is Map && requiredFields.every((field) => event[field] is String));
    if (!wellFormed) {
      return json(400, {'events': ['The batch must have 1 to 100 well-formed events.']});
    }
    return http.Response('', 204);
  }

  /// The events requests sent to [endpoint] (`notifications` or `devices`).
  List<RecordedRequest> eventRequests(String endpoint) => requestsTo('POST', '/events/$endpoint/');

  /// Answers later [method] requests whose path ends with [pathSuffix] with
  /// [respond]'s response, or the error it throws: the next [times] ones, or
  /// all of them if null. The latest match wins.
  void answer(String method, String pathSuffix, FutureOr<http.Response> Function() respond, {int? times}) {
    _answers.add(_Answer(method, pathSuffix, respond, times));
  }

  /// A [BackendClient] talking to this backend that retries without waiting.
  BackendClient backendClient({Duration timeout = const Duration(seconds: 1)}) =>
      BackendClient(httpClient: client, timeout: timeout, retryDelays: instantRetryDelays);

  /// Runs [body] with every `http.Client()` created inside it talking to this backend.
  Future<T> run<T>(Future<T> Function() body) => http.runWithClient(body, () => client);

  List<RecordedRequest> requestsTo(String method, String pathSuffix) =>
      requests.where((request) => request.method == method && request.path.endsWith(pathSuffix)).toList();

  /// A JSON response with [status] and [body], like the backend sends.
  static http.Response json(int status, Object body) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  /// A 429 like the backend's rate limiting sends, asking to wait [seconds],
  /// or without a `Retry-After` header if null.
  static http.Response rateLimited([int? seconds = 30]) => http.Response(
        jsonEncode({'detail': 'Request was throttled.'}),
        429,
        headers: {'content-type': 'application/json', if (seconds != null) 'retry-after': '$seconds'},
      );

  /// An HTML error page with [status], like a proxy in front of the backend sends.
  static http.Response html(int status) =>
      http.Response('<html><body>Bad Gateway</body></html>', status, headers: {'content-type': 'text/html'});

  /// Throws the error the HTTP client raises when the backend can't be reached.
  static http.Response networkError() => throw http.ClientException('Connection refused');

  /// Never answers, like a backend that hangs, so the request times out.
  static Future<http.Response> noAnswer() => Completer<http.Response>().future;
}

/// Retry delays for tests: as many retries as the default, without the waiting.
const instantRetryDelays = [Duration.zero, Duration.zero];

class _Answer {
  _Answer(this.method, this.pathSuffix, this.respond, this.remaining);

  final String method;
  final String pathSuffix;
  final FutureOr<http.Response> Function() respond;
  int? remaining;
}

/// Reads what the SDK stored under [key], as it would be after a relaunch.
Future<String?> storedValue(String key) => SharedPreferencesAsync().getString(key);

/// Replaces SharedPreferences with an in-memory store holding [values].
void useInMemoryPreferences([Map<String, String> values = const {}]) {
  SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.withData(Map<String, Object>.of(values));
}

/// Native side of the plugin, answering with fixed tokens and OS version.
class FakeNotificationBackendPlatform
    with MockPlatformInterfaceMixin
    implements NotificationBackendPlatform {
  FakeNotificationBackendPlatform({
    this.permissionToken,
    this.token,
    this.operatingSystemVersion = '17.5',
    this.apnsEnvironment = 'development',
    this.localeAndTimezone = const LocaleAndTimezone(language: 'da-DK', country: 'DK', timezone: 'Europe/Copenhagen'),
  });

  String? permissionToken;
  String? token;
  String? operatingSystemVersion;
  String? apnsEnvironment;
  int getApnsEnvironmentCalls = 0;
  int askForPermissionCalls = 0;

  /// The settings dialog texts the last [askForPermission] call was given.
  Map<String, String?>? lastSettingsTexts;
  int getTokenCalls = 0;
  int getOperatingSystemVersionCalls = 0;

  @override
  Future<String?> askForPermission({
    String? settingsTitle,
    String? settingsMessage,
    String? settingsOpenButton,
    String? settingsCancelButton,
  }) async {
    askForPermissionCalls++;
    lastSettingsTexts = {
      'settingsTitle': settingsTitle,
      'settingsMessage': settingsMessage,
      'settingsOpenButton': settingsOpenButton,
      'settingsCancelButton': settingsCancelButton,
    };
    return permissionToken;
  }

  /// Thrown by [getToken] instead of answering, when set.
  Object? getTokenError;

  @override
  Future<String?> getToken() async {
    getTokenCalls++;
    final error = getTokenError;
    if (error != null) throw error;
    return token;
  }

  @override
  Future<String?> getOperatingSystemVersion() async {
    getOperatingSystemVersionCalls++;
    return operatingSystemVersion;
  }

  LocaleAndTimezone localeAndTimezone;
  int getLocaleAndTimezoneCalls = 0;

  /// Thrown by [getLocaleAndTimezone] instead of answering, when set.
  Object? localeAndTimezoneError;

  @override
  Future<LocaleAndTimezone> getLocaleAndTimezone() async {
    getLocaleAndTimezoneCalls++;
    final error = localeAndTimezoneError;
    if (error != null) throw error;
    return localeAndTimezone;
  }

  @override
  Future<String?> getApnsEnvironment() async {
    getApnsEnvironmentCalls++;
    return apnsEnvironment;
  }

  /// Every state passed to [shareState], in order.
  final List<Map<String, String?>> sharedStates = [];

  /// Thrown by [shareState] instead of recording the state, when set.
  Object? shareStateError;

  @override
  Future<void> shareState({required String applicationId, required String baseUrl, String? subscriptionId}) async {
    final error = shareStateError;
    if (error != null) throw error;
    sharedStates.add({'applicationId': applicationId, 'baseUrl': baseUrl, 'subscriptionId': subscriptionId});
  }

  /// The native event queue, oldest first. It outlives a [NotificationBackend]
  /// instance, like the files on a device, so a relaunch sees what's left.
  final List<QueuedEvent> queuedEvents = [];
  int _queuedEventCount = 0;
  int pendingEventsCalls = 0;

  /// Thrown by [pendingEvents] and [removeEvents] instead of answering, when set.
  Object? pendingEventsError;
  Object? removeEventsError;

  /// Thrown by [queueEvent] instead of queueing, when set.
  Object? queueEventError;

  @override
  Future<String> queueEvent({required String endpoint, String? subscriptionId, required Map<String, Object?> event}) async {
    final error = queueEventError;
    if (error != null) throw error;
    final name = 'event-${_queuedEventCount++}';
    queuedEvents.add(QueuedEvent(name: name, endpoint: endpoint, subscriptionId: subscriptionId, event: event));
    return name;
  }

  @override
  Future<List<QueuedEvent>> pendingEvents() async {
    pendingEventsCalls++;
    final error = pendingEventsError;
    if (error != null) throw error;
    return List.of(queuedEvents);
  }

  @override
  Future<void> removeEvents(List<String> names) async {
    final error = removeEventsError;
    if (error != null) throw error;
    queuedEvents.removeWhere((event) => names.contains(event.name));
  }

  /// Every value passed to [setShowInForeground], in order.
  final List<bool?> showInForegroundCalls = [];

  /// Thrown by [setShowInForeground] instead of recording the value, when set.
  Object? setShowInForegroundError;

  /// Awaited by [setShowInForeground] before answering, when set, which
  /// holds up [NotificationBackend.init]'s setup.
  Future<void>? setShowInForegroundGate;

  @override
  Future<void> setShowInForeground(bool? show) async {
    await setShowInForegroundGate;
    final error = setShowInForegroundError;
    if (error != null) throw error;
    showInForegroundCalls.add(show);
  }

  /// What [getPermissionStatus] answers.
  NotificationPermission permission = NotificationPermission.notDetermined;

  /// Awaited by [getPermissionStatus] before answering, when set, which holds
  /// up the device events recorded after a write.
  Future<void>? permissionStatusGate;

  @override
  Future<NotificationPermission> getPermissionStatus() async {
    await permissionStatusGate;
    return permission;
  }

  /// The subscription id of every [reportDeliveredNotifications] call, in order.
  final List<String?> reportDeliveredNotificationsCalls = [];

  @override
  Future<int> reportDeliveredNotifications({String? subscriptionId}) async {
    reportDeliveredNotificationsCalls.add(subscriptionId);
    return 0;
  }
}

/// A device event of [eventType], as the backend takes it.
Map<String, Object?> deviceEvent(String eventType) =>
    {'event_type': eventType, 'occurred_at': '2026-10-07T11:30:00.000+02:00'};

/// A notification event of [eventType] for [notificationId], as the backend takes it.
Map<String, Object?> notificationEvent(String eventType, {String notificationId = 'notification-id'}) =>
    {'notification_id': notificationId, 'event_type': eventType, 'occurred_at': '2026-10-07T11:30:00.000+02:00'};
