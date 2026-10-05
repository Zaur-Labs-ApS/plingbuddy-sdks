import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:notification_backend/src/notification_backend_exception.dart';

/// Returns the backend's names for the platform the app runs on: the push
/// `provider` (`apple` for APNs on iOS, `firebase` for FCM on Android) and the
/// `operatingSystem` (`ios` or `android`).
///
/// Throws an [UnsupportedError] on the web and on any other platform, which
/// the backend has no push provider for.
({String provider, String operatingSystem}) currentPlatformNames() {
  // On the web, defaultTargetPlatform is the browser's OS, which can be Android or iOS.
  if (kIsWeb) {
    throw UnsupportedError('notification_backend does not support the web');
  }
  return switch (defaultTargetPlatform) {
    TargetPlatform.iOS => (provider: "apple", operatingSystem: "ios"),
    TargetPlatform.android => (provider: "firebase", operatingSystem: "android"),
    _ => throw UnsupportedError('notification_backend only supports iOS and Android, not $defaultTargetPlatform'),
  };
}

/// Parses [baseUrl] and makes sure its path ends with `/`, so endpoint paths
/// resolved against it keep any prefix, e.g. `https://example.com/push/`.
///
/// Throws a [FormatException] if [baseUrl] isn't a valid URL.
Uri normalizedBaseUrl(String baseUrl) {
  final url = Uri.parse(baseUrl);
  return url.path.endsWith('/') ? url : url.replace(path: '${url.path}/');
}

/// Headers for every request to the backend, which only accepts JSON bodies.
const Map<String, String> jsonHeaders = {"content-type": "application/json"};

const Set<int> _successStatusCodes = {200, 201, 204};

/// Awaits [request] and returns its response if the backend accepted it, that
/// is answered 200, 201 or 204.
///
/// Throws a [NotificationBackendException] for any other status, with the
/// decoded error body, or without a status code if the backend couldn't be
/// reached or didn't answer in time.
Future<http.Response> checkedResponse(Future<http.Response> request) async {
  final http.Response response;
  try {
    response = await request;
  } on http.ClientException catch (error) {
    throw NotificationBackendException('Could not reach the backend', cause: error);
  } on TimeoutException catch (error) {
    throw NotificationBackendException('The backend did not answer in time', cause: error);
  }

  if (!_successStatusCodes.contains(response.statusCode)) {
    throw NotificationBackendException(
      'The backend refused the request',
      statusCode: response.statusCode,
      errors: _decodeObject(response) ?? const {},
    );
  }
  return response;
}

/// Returns the `uuid` from a register endpoint's answer, which is 201 for a
/// new record and 200 for an existing one.
///
/// Throws a [NotificationBackendException] if [response] has another status
/// or its body isn't a JSON object with a string `uuid`.
String uuidFromResponse(http.Response response) {
  if (response.statusCode != 200 && response.statusCode != 201) {
    throw NotificationBackendException(
      'Expected a registration answer',
      statusCode: response.statusCode,
    );
  }

  final uuid = _decodeObject(response)?['uuid'];
  if (uuid is! String || uuid.isEmpty) {
    throw NotificationBackendException(
      'The backend answered without a uuid',
      statusCode: response.statusCode,
    );
  }
  return uuid;
}

/// Decodes [response]'s body as a JSON object, or returns null if it's empty,
/// not JSON (e.g. a proxy's HTML error page) or not an object.
Map<String, Object?>? _decodeObject(http.Response response) {
  try {
    final decoded = jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
    return decoded is Map ? Map<String, Object?>.from(decoded) : null;
  } on FormatException {
    return null;
  }
}
