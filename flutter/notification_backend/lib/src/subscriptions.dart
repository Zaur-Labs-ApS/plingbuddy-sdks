import 'dart:convert';

import 'package:notification_backend/src/backend_client.dart';
import 'package:notification_backend/src/common.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';
import 'package:notification_backend/src/state_store.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Optional fields describing this device's subscription, passed to
/// `NotificationBackend.init`. The SDK sends them with every subscription
/// write and sends them again when they change.
class SubscriptionData {
  /// Free-form JSON values about the device, such as its model. The backend
  /// merges them into what it has, so leaving a key out doesn't remove it.
  final Map<String, Object?>? deviceProperties;

  /// Returns the fields that are set, keyed by their backend names.
  Map<String, Object?> getPayload() {
    final Map<String, Object?> payload = {};

    if (deviceProperties != null) {
      payload["device_properties"] = deviceProperties;
    }

    return payload;
  }

  /// Creates subscription fields with optional [deviceProperties].
  SubscriptionData({this.deviceProperties});
}

// The backend stores app_version, operating_system and operating_system_version
// with max_length=255 and rejects the whole subscription when one is longer.
const int _maxDeviceFieldLength = 255;

String _clampDeviceField(String value) =>
    value.length > _maxDeviceFieldLength ? value.substring(0, _maxDeviceFieldLength) : value;

/// Turns the `aps-environment` entitlement the iOS side reports
/// (`development` or `production`) into the backend's `environment` value,
/// `sandbox` or `production`.
///
/// Anything other than `development`, including null, is `production`, the
/// same fallback the iOS side uses for a profile it can't read, so an Apple
/// subscription always has an environment.
String apnsEnvironmentFor(String? entitlement) => entitlement == 'development' ? 'sandbox' : 'production';

/// Registers and updates this device's subscription (its push token and
/// device fields), keeping its id and what was last sent in the [StateStore].
class SubscriptionService {
  final BackendClient _client;
  final Uri _baseUrl;
  final StateStore _stateStore;
  final PackageInfo _packageInfo;
  final String _operatingSystemVersion;
  final String? _environment;

  final String _applicationId;

  /// Returns the stored subscription id, or null if none is registered yet.
  Future<String?> getSubscriptionId() async {
    return await _stateStore.getValue(key: subscriptionSPKey);
  }

  /// Returns the push token last sent to the backend, or null if none was.
  Future<String?> getLastSeenToken() async {
    return await _stateStore.getValue(key: lastSeenDeviceTokenSPKey);
  }

  /// Whether the backend already has [token] and the device fields (app and
  /// OS versions, subscription state, [subscriptionData]) this device would
  /// send now, so an update can be skipped.
  Future<bool> isUpToDate({String? token, SubscriptionData? subscriptionData}) async {
    final fingerprint = _deviceFingerprint(getUpdatePayload(token: token, subscriptionData: subscriptionData));
    return token == await getLastSeenToken() && fingerprint == await _stateStore.getValue(key: lastSentDeviceSPKey);
  }

  /// The device fields of [payload], without the ids and provider that only
  /// the register payload has, and without the token, which is compared on its own.
  String _deviceFingerprint(Map<String, Object?> payload) {
    final deviceFields = Map.of(payload)
      ..remove("application_id")
      ..remove("recipient_id")
      ..remove("provider")
      ..remove("provider_token");
    return jsonEncode(deviceFields);
  }

  Future<void> _storeSent(Map<String, Object?> payload) async {
    await _stateStore.setValue(key: lastSeenDeviceTokenSPKey, value: payload["provider_token"] as String?);
    await _stateStore.setValue(key: lastSentDeviceSPKey, value: _deviceFingerprint(payload));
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
  Map<String, Object?> getRegisterPayload({required String recipientId, String? token, SubscriptionData? subscriptionData}) {
    return {
      ...getUpdatePayload(token: token, subscriptionData: subscriptionData),
      "recipient_id": recipientId,
      "provider": getProviderByPlatform(),
    };
  }

  /// Builds the JSON body for `PUT <id>/update_info/` describing this device:
  /// the push [token] (null means unsubscribed), the app and OS versions, the
  /// APNs environment (on iOS only) and any extra [subscriptionData].
  ///
  /// It has no recipient or provider, since the backend ignores both on
  /// update. The version fields are cut to the backend's 255-character limit.
  /// Throws an [UnsupportedError] on platforms other than iOS and Android.
  Map<String, Object?> getUpdatePayload({String? token, SubscriptionData? subscriptionData}) {
    Map<String, Object?> payload = {
      "application_id": _applicationId,
      "provider_token": token,
      "is_subscribed": token != null,
      "app_version": _clampDeviceField(_packageInfo.version),
      "operating_system": _clampDeviceField(currentPlatformNames().operatingSystem),
      "operating_system_version": _clampDeviceField(_operatingSystemVersion),
      if (_environment != null) "environment": _environment,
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
        await _stateStore.setValue(key: subscriptionSPKey, value: null);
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
  /// stores its id and what was sent (see [isUpToDate]), and returns the id.
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request, can't be reached or answers without a uuid; nothing is stored then.
  Future<String> createSubscription({required Map<String, Object?> payload}) async {
    final response = await _client.send(
      'POST',
      _baseUrl.resolve("sdk/v1/subscriptions/register/"),
      payload,
      // The backend matches a token to its existing subscription; without one
      // every registration creates a new subscription.
      idempotent: payload["provider_token"] != null,
    );

    final uuid = uuidFromResponse(response);
    await _stateStore.setValue(key: subscriptionSPKey, value: uuid);
    await _storeSent(payload);
    return uuid;
  }

  /// Updates the subscription [subscriptionId] with [payload] (see
  /// [getUpdatePayload]) and stores what was sent (see [isUpToDate]).
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request or can't be reached; nothing is stored then.
  Future<void> updateSubscription({required String subscriptionId, required Map<String, Object?> payload}) async {
    await _client.send(
      'PUT',
      _baseUrl.resolve("sdk/v1/subscriptions/$subscriptionId/update_info/"),
      payload,
      idempotent: true,
    );

    await _storeSent(payload);
  }

  /// Registers this device under [recipientId] instead of the recipient it
  /// belongs to now, for example when another user signs in.
  ///
  /// With a [token], the backend finds the existing subscription by it and
  /// moves it. Without one there's nothing to find it by, so a new
  /// subscription is registered and the old one stays with its recipient.
  /// Recovers and throws like [createUpdateSubscription].
  Future<void> moveToRecipient({
    required String recipientId,
    String? token,
    SubscriptionData? subscriptionData,
    Future<String> Function()? reregisterRecipient,
  }) async {
    await _stateStore.setValue(key: subscriptionSPKey, value: null);
    await createUpdateSubscription(
      recipientId: recipientId,
      token: token,
      subscriptionData: subscriptionData,
      reregisterRecipient: reregisterRecipient,
    );
  }


  /// Creates a service that registers and updates this device's subscription
  /// for [applicationId] at [baseUrl] over [client], keeping its ids in [stateStore].
  ///
  /// [packageInfo] supplies the app version and [operatingSystemVersion] the
  /// short OS version (see `NotificationBackendPlatform.getOperatingSystemVersion`)
  /// sent with every subscription payload, as is [environment] if given: the
  /// APNs environment, `sandbox` or `production` (see [apnsEnvironmentFor]),
  /// which the backend requires on iOS and refuses on Android.
  /// [baseUrl] must end with `/` (see `normalizedBaseUrl`).
  SubscriptionService({required StateStore stateStore, required String applicationId, required Uri baseUrl, required PackageInfo packageInfo, required String operatingSystemVersion, String? environment, required BackendClient client}) : _client = client, _packageInfo = packageInfo, _operatingSystemVersion = operatingSystemVersion, _environment = environment, _baseUrl = baseUrl, _applicationId = applicationId, _stateStore = stateStore;
}