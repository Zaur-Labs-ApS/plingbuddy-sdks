import 'dart:convert';
import 'dart:io';

import 'package:notification_backend/common.dart';
import 'package:notification_backend/notification_backend_exception.dart';
import 'package:notification_backend/token_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/retry.dart';
import 'package:package_info_plus/package_info_plus.dart';

class SubscriptionData {
  final Map? deviceProperties;

  Map getPayload() {
    Map payload = {};

    if (deviceProperties != null) {
      payload["device_properties"] = deviceProperties;
    }

    return payload;
  }

  SubscriptionData({this.deviceProperties});
}

// The backend stores app_version, operating_system and operating_system_version
// with max_length=50 and rejects the whole subscription when one is longer.
const int _maxDeviceFieldLength = 50;

String _clampDeviceField(String value) =>
    value.length > _maxDeviceFieldLength ? value.substring(0, _maxDeviceFieldLength) : value;

class SubscriptionService {
  final http.Client _httpClient = RetryClient(http.Client());
  final Uri _baseUrl;
  final TokenStore _tokenStore;
  final PackageInfo _packageInfo;
  final String _operatingSystemVersion;

  final String _applicationId;

  Future<String?> getSubscriptionId() async {
    return await _tokenStore.getToken(key: subscriptionSPKey);
  }

  Future<String?> getLastSeenToken() async {
    return await _tokenStore.getToken(key: lastSeenDeviceTokenSPKey);
  }

  String getProviderByPlatform() {
    if (Platform.isIOS) {
      return "apple";
    } else if (Platform.isAndroid) {
      return "firebase";
    }
    return "unknown";
  }

  /// Builds the JSON body describing this device for the subscription
  /// endpoints: [recipientId], the push [token] (null means unsubscribed),
  /// the app and OS versions, and any extra [subscriptionData].
  ///
  /// The version fields are cut to the backend's 50-character limit.
  Map getPayload({required String recipientId, String? token, SubscriptionData? subscriptionData}) {
    Map payload = {
      "application_id": _applicationId,
      "recipient_id": recipientId,
      "provider": getProviderByPlatform(),
      "provider_token": token,
      "is_subscribed": token != null ? true : false,
      "app_version": _clampDeviceField(_packageInfo.version),
      "operating_system": _clampDeviceField(Platform.operatingSystem),
      "operating_system_version": _clampDeviceField(_operatingSystemVersion),
    };

    if (subscriptionData != null) {
      payload = {
        ...payload,
        ...subscriptionData.getPayload()
      };
    }
  
    return payload;
  }

  /// Updates the stored subscription, or registers one for [recipientId] if
  /// none is stored yet, with the push [token] and [subscriptionData].
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request or can't be reached; the last sent token is then left as it was.
  Future<void> createUpdateSubscription({required String recipientId, String? token, SubscriptionData? subscriptionData}) async {
    String? subscriptionId = await getSubscriptionId();
    Map payload = getPayload(recipientId: recipientId, token: token, subscriptionData: subscriptionData);

    if (subscriptionId != null) {
      await updateSubscription(subscriptionId: subscriptionId, payload: payload);
    } else {
      await createSubscription(payload: payload);
    }
  }

  /// Registers a subscription with [payload] (see [getPayload]),
  /// stores its id and the token sent, and returns the id.
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request, can't be reached or answers without a uuid; nothing is stored then.
  Future<String> createSubscription({required Map payload}) async {
    final response = await checkedResponse(_httpClient.post(
      _baseUrl.resolve("/sdk/v1/subscriptions/register/"),
      headers: jsonHeaders,
      body: jsonEncode(payload)
    ));

    final uuid = uuidFromResponse(response);
    await _tokenStore.setToken(key: subscriptionSPKey, value: uuid);
    await _tokenStore.setToken(key: lastSeenDeviceTokenSPKey, value: payload["provider_token"]);
    return uuid;
  }

  /// Updates the subscription [subscriptionId] with [payload] (see
  /// [getPayload]) and stores the token sent.
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request or can't be reached; nothing is stored then.
  Future<void> updateSubscription({required String subscriptionId, required Map payload}) async {
    await checkedResponse(_httpClient.put(
      _baseUrl.resolve("/sdk/v1/subscriptions/$subscriptionId/update_info/"),
      headers: jsonHeaders,
      body: jsonEncode(payload)
    ));

    await _tokenStore.setToken(key: lastSeenDeviceTokenSPKey, value: payload["provider_token"]);
  }


  /// Creates a service that registers and updates this device's subscription
  /// for [applicationId] at [baseUrl], keeping its ids in [tokenStore].
  ///
  /// [packageInfo] supplies the app version and [operatingSystemVersion] the
  /// short OS version (see `NotificationBackendPlatform.getOperatingSystemVersion`)
  /// sent with every subscription payload.
  SubscriptionService({required TokenStore tokenStore, required String applicationId, required Uri baseUrl, required PackageInfo packageInfo, required String operatingSystemVersion}) : _packageInfo = packageInfo, _operatingSystemVersion = operatingSystemVersion, _baseUrl = baseUrl, _applicationId = applicationId, _tokenStore = tokenStore;
}