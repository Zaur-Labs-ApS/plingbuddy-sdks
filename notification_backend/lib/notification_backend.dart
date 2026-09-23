
import 'dart:convert';
import 'dart:developer';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'notification_backend_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/retry.dart';

class NotificationBackend {
  static const _defaultBaseUrl = 'https://api.yourdomain.com';
  Uri _baseUrl = Uri.parse(_defaultBaseUrl);
  final http.Client _httpClient = RetryClient(http.Client());

  AppLifecycleListener? _lifecycleListener;

  late final SharedPreferencesAsync _sharedPreferences;
  late final PackageInfo _packageInfo;

  static const String _recipientSPKey = "notification_backend_recipient_id";
  static const String _subscriptionSPKey = "notification_backend_subscription_id";
  static const String _lastSeenDeviceTokenSPKey = "notification_backend_last_seen_device_token";

  late String _applicationId;

  String? _recipientId;
  String? _externalId;
  String? _subscriptionId;
  String? _lastSeenDeviceToken;

  Future<void> init({required String applicationId, String baseUrl = _defaultBaseUrl, String? externalId}) async {
    _baseUrl = Uri.parse(baseUrl);

    _lifecycleListener ??= AppLifecycleListener(
      onResume: _syncToken
    );

    _sharedPreferences = SharedPreferencesAsync();
    _packageInfo = await PackageInfo.fromPlatform();

    _applicationId = applicationId;
    _externalId = externalId;

    await _loadTokens();
    await _createUpdateRecipient();
    await _syncToken();
  }

  Future<void> _loadTokens() async {
    _recipientId = await _sharedPreferences.getString(_recipientSPKey);
    _subscriptionId = await _sharedPreferences.getString(_subscriptionSPKey);
    _lastSeenDeviceToken = await _sharedPreferences.getString(_lastSeenDeviceTokenSPKey);
  }

  Future<void> _setToken({required String tokenKey, required String? value}) async {
    if (value != null) {
      await _sharedPreferences.setString(tokenKey, value);
    } else {
      await _sharedPreferences.remove(tokenKey);
    }
  }

  Future<void> _createUpdateRecipient() async {
    if (_recipientId != null) {
      await updateRecipient(recipientUUID: _recipientId!);
    } else {
      await createRecipient();
    }
  }
  
  String? _getUUIDFromResponse(http.Response response) {
    final Map decodedResponse = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
    if (decodedResponse.containsKey("uuid")) {
      return decodedResponse["uuid"];
    }
    return null;
  }

  Future<String?> createRecipient() async {
    Map payload = {
      "application_id": _applicationId,
    };

    if (_externalId != null) {
      payload["external_id"] = _externalId;
    }

    final http.Response response = await _httpClient.post(
      _baseUrl.resolve("/sdk/v1/subscriptions/recipients/register/"),
      headers: {
        "content-type": "application/json"
      },
      body: jsonEncode(payload)
    );

    String? uuid = _getUUIDFromResponse(response);

    if (uuid != null && _recipientId != uuid) {
      await _setToken(tokenKey: _recipientSPKey, value: uuid);
    }

    _recipientId = uuid;

    return uuid;
  }

  Future<bool> updateRecipient({required String recipientUUID}) async {
    Map payload = {
      "application_id": _applicationId,
    };

    if (_externalId != null) {
      payload["external_id"] = _externalId;
    }

    await _httpClient.put(
      _baseUrl.resolve("/sdk/v1/subscriptions/recipients/$recipientUUID/update_info/"),
      headers: {
        "Content-Type": "application/json"
      },
      body: jsonEncode(payload)
    );

    return true;
  }

  String getProviderByPlatform() {
    if (Platform.isIOS) {
      return "apple";
    } else if (Platform.isAndroid) {
      return "firebase";
    }
    return "unknown";
  }

  Future<void> _createUpdateSubscription({String? token}) async {
    if (_subscriptionId != null) {
      await updateSubscription(token: token);
    } else {
      await createSubscription(token: token);
    }
  }

  Future<String?> createSubscription({String? token}) async {
    final http.Response response = await _httpClient.post(
      _baseUrl.resolve("/sdk/v1/subscriptions/register/"),
      headers: {
        "content-type": "application/json"
      },
      body: jsonEncode({
        "application_id": _applicationId,
        "recipient_id": _recipientId,
        "provider": getProviderByPlatform(),
        "provider_token": token,
        "is_subscribed": token != null ? true : false,
        "app_version": _packageInfo.version,
        "operating_system": Platform.operatingSystem,
        "operating_system_version": Platform.operatingSystemVersion,
      })
    );
    
    final uuid = _getUUIDFromResponse(response);
    if (uuid != null && _subscriptionId != uuid) {
      await _setToken(tokenKey: _subscriptionSPKey, value: uuid);
    }
    await _setToken(tokenKey: _lastSeenDeviceTokenSPKey, value: token);
    _subscriptionId = uuid;
    _lastSeenDeviceToken = token;
    return uuid;
  }

  Future<bool> updateSubscription({String? token}) async {
    await _httpClient.put(
      _baseUrl.resolve("/sdk/v1/subscriptions/$_subscriptionId/update_info/"),
      headers: {
        "content-type": "application/json"
      },
      body: jsonEncode({
        "application_id": _applicationId,
        "provider": getProviderByPlatform(),
        "provider_token": token,
        "is_subscribed": token != null ? true : false,
        "app_version": _packageInfo.version,
        "operating_system": Platform.operatingSystem,
        "operating_system_version": Platform.operatingSystemVersion,
      })
    );
    
    await _setToken(tokenKey: _lastSeenDeviceTokenSPKey, value: token);
    _lastSeenDeviceToken = token;
    return true;
  }


  Future<bool> askForPermission() async {
    String? token = await NotificationBackendPlatform.instance.askForPermission();

    await createSubscription(token: token);
    return token != null;
  }

  Future<String?> getToken() async {
    String? token = await NotificationBackendPlatform.instance.getToken();
    return token;
  }


  Future<void> _syncToken() async {
    final token = await NotificationBackendPlatform.instance.getToken();
    if (token == null || token == _lastSeenDeviceToken) return;

    await _createUpdateSubscription(token: token);
  }

  Future<String?> getPlatformVersion() async {
    String? platformVersion = await NotificationBackendPlatform.instance.getPlatformVersion();
    return "$platformVersion LOL";
  }

  void dispose() => _lifecycleListener?.dispose();
}
