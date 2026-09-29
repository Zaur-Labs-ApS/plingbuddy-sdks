import 'dart:convert';
import 'dart:io';

import 'package:notification_backend/common.dart';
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

class SubscriptionService {
  final http.Client _httpClient = RetryClient(http.Client());
  final Uri _baseUrl;
  final TokenStore _tokenStore;
  final PackageInfo _packageInfo;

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

  Map getPayload({required String recipientId, String? token, SubscriptionData? subscriptionData}) {
    Map payload = {
      "application_id": _applicationId,
      "recipient_id": recipientId,
      "provider": getProviderByPlatform(),
      "provider_token": token,
      "is_subscribed": token != null ? true : false,
      "app_version": _packageInfo.version,
      "operating_system": Platform.operatingSystem,
      "operating_system_version": Platform.operatingSystemVersion,
    };

    if (subscriptionData != null) {
      payload = {
        ...payload,
        ...subscriptionData.getPayload()
      };
    }
  
    return payload;
  }

  Future<void> createUpdateSubscription({required String recipientId, String? token, SubscriptionData? subscriptionData}) async {
    String? subscriptionId = await getSubscriptionId();
    Map payload = getPayload(recipientId: recipientId, token: token, subscriptionData: subscriptionData);

    if (subscriptionId != null) {
      await updateSubscription(subscriptionId: subscriptionId, payload: payload);
    } else {
      await createSubscription(payload: payload);
    }
  }

  Future<String?> createSubscription({required Map payload}) async {
    final http.Response response = await _httpClient.post(
      _baseUrl.resolve("/sdk/v1/subscriptions/register/"),
      headers: {
        "content-type": "application/json"
      },
      body: jsonEncode(payload)
    );
    
    final uuid = getUUIDFromResponse(response);
    if (uuid != null) {
      await _tokenStore.setToken(key: subscriptionSPKey, value: uuid);
    }

    String? token = payload["provider_token"];
    await _tokenStore.setToken(key: lastSeenDeviceTokenSPKey, value: token);
    return uuid;
  }

  Future<bool> updateSubscription({required String subscriptionId, required Map payload}) async {
    await _httpClient.put(
      _baseUrl.resolve("/sdk/v1/subscriptions/$subscriptionId/update_info/"),
      headers: {
        "content-type": "application/json"
      },
      body: jsonEncode(payload)
    );
    
    String? token = payload["provider_token"];
    await _tokenStore.setToken(key: lastSeenDeviceTokenSPKey, value: token);
    return true;
  }


  SubscriptionService({required TokenStore tokenStore, required String applicationId, required Uri baseUrl, required PackageInfo packageInfo}) : _packageInfo = packageInfo, _baseUrl = baseUrl, _applicationId = applicationId, _tokenStore = tokenStore;
}