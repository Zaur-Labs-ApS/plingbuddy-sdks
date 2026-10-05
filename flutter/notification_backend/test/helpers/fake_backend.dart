import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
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
/// registrations with the configured UUIDs.
class FakeBackend {
  FakeBackend({this.recipientUuid = 'recipient-uuid', this.subscriptionUuid = 'subscription-uuid'});

  String? recipientUuid;
  String? subscriptionUuid;
  final List<RecordedRequest> requests = [];

  late final http.Client client = MockClient((request) async {
    requests.add(RecordedRequest(
      request.method,
      request.url,
      request.headers,
      jsonDecode(request.body) as Map,
    ));

    if (request.url.path.endsWith('/recipients/register/')) {
      return _json(201, recipientUuid == null ? {} : {'uuid': recipientUuid});
    }
    if (request.url.path.endsWith('/subscriptions/register/')) {
      return _json(201, subscriptionUuid == null ? {} : {'uuid': subscriptionUuid});
    }
    return _json(200, {});
  });

  /// Runs [body] with every `http.Client()` created inside it talking to this backend.
  Future<T> run<T>(Future<T> Function() body) => http.runWithClient(body, () => client);

  List<RecordedRequest> requestsTo(String method, String pathSuffix) =>
      requests.where((r) => r.method == method && r.path.endsWith(pathSuffix)).toList();

  static http.Response _json(int status, Map body) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});
}

/// Replaces SharedPreferences with an in-memory store holding [values].
void useInMemoryPreferences([Map<String, String> values = const {}]) {
  SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.withData(Map<String, Object>.of(values));
}

/// Native side of the plugin, answering with fixed tokens and OS version.
class FakeNotificationBackendPlatform
    with MockPlatformInterfaceMixin
    implements NotificationBackendPlatform {
  FakeNotificationBackendPlatform({this.permissionToken, this.token, this.operatingSystemVersion = '17.5'});

  String? permissionToken;
  String? token;
  String? operatingSystemVersion;
  int askForPermissionCalls = 0;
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
    return permissionToken;
  }

  @override
  Future<String?> getToken() async {
    getTokenCalls++;
    return token;
  }

  @override
  Future<String?> getOperatingSystemVersion() async {
    getOperatingSystemVersionCalls++;
    return operatingSystemVersion;
  }
}
