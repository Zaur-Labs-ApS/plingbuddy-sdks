import 'dart:convert';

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

  /// Returns the backend's push provider for this platform: `apple` (APNs)
  /// on iOS, `firebase` (FCM) on Android.
  ///
  /// Throws an [UnsupportedError] on any other platform, which the backend
  /// has no provider for.
  String getProviderByPlatform() => currentPlatformNames().provider;

  /// Builds the JSON body for `POST register/`: the update payload (see
  /// [getUpdatePayload]) plus [recipientId] and the push provider.
  ///
  /// Throws an [UnsupportedError] on platforms other than iOS and Android.
  Map getRegisterPayload({required String recipientId, String? token, SubscriptionData? subscriptionData}) {
    return {
      ...getUpdatePayload(token: token, subscriptionData: subscriptionData),
      "recipient_id": recipientId,
      "provider": getProviderByPlatform(),
    };
  }

  /// Builds the JSON body for `PUT <id>/update_info/` describing this device:
  /// the push [token] (null means unsubscribed), the app and OS versions, and
  /// any extra [subscriptionData].
  ///
  /// It has no recipient or provider, since the backend ignores both on
  /// update. The version fields are cut to the backend's 50-character limit.
  /// Throws an [UnsupportedError] on platforms other than iOS and Android.
  Map getUpdatePayload({String? token, SubscriptionData? subscriptionData}) {
    Map payload = {
      "application_id": _applicationId,
      "provider_token": token,
      "is_subscribed": token != null,
      "app_version": _clampDeviceField(_packageInfo.version),
      "operating_system": _clampDeviceField(currentPlatformNames().operatingSystem),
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
  /// Recovers once from answers that mean the stored ids are stale:
  /// - the backend no longer knows the subscription: registers a new one;
  /// - another subscription already has [token] (e.g. an iOS reinstall keeps
  ///   the APNs token): registers with the token, which moves that
  ///   subscription to [recipientId], and stores its id;
  /// - registering is refused because the backend no longer knows
  ///   [recipientId]: calls [reregisterRecipient] for a new recipient id and
  ///   registers once more. Without it, the error is thrown.
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request (including an unknown application id, which is never retried)
  /// or can't be reached; the last sent token is then left as it was.
  Future<void> createUpdateSubscription({
    required String recipientId,
    String? token,
    SubscriptionData? subscriptionData,
    Future<String> Function()? reregisterRecipient,
  }) async {
    String? subscriptionId = await getSubscriptionId();

    if (subscriptionId != null) {
      try {
        await updateSubscription(
          subscriptionId: subscriptionId,
          payload: getUpdatePayload(token: token, subscriptionData: subscriptionData),
        );
        return;
      } on NotificationBackendException catch (error) {
        final tokenTaken = token != null && error.hasErrorFor('provider_token');
        if (!error.isNotFound && !tokenTaken) rethrow;
        await _tokenStore.setToken(key: subscriptionSPKey, value: null);
      }
    }

    try {
      await createSubscription(
        payload: getRegisterPayload(recipientId: recipientId, token: token, subscriptionData: subscriptionData),
      );
    } on NotificationBackendException catch (error) {
      final recipientUnknown = error.hasErrorFor('recipient_id') && !error.isInvalidApplication;
      if (!recipientUnknown || reregisterRecipient == null) rethrow;

      final newRecipientId = await reregisterRecipient();
      await createSubscription(
        payload: getRegisterPayload(recipientId: newRecipientId, token: token, subscriptionData: subscriptionData),
      );
    }
  }

  /// Registers a subscription with [payload] (see [getRegisterPayload]),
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
  /// [getUpdatePayload]) and stores the token sent.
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