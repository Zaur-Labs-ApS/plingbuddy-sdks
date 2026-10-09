import 'package:notification_backend/src/backend_client.dart';
import 'package:notification_backend/src/common.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';
import 'package:notification_backend/src/state_store.dart';

/// Optional profile fields of the recipient (the person using the app),
/// passed to `NotificationBackend.init`. Fields left null aren't sent, so the
/// backend keeps what it has.
class RecipientData {
  /// The recipient's email address.
  final String? email;

  /// ISO 3166-1 alpha-2 country code such as `DK`. Sent in upper case, which
  /// is the only form the backend accepts.
  final String? countryCode;
  /// The language notifications should be in: a language code such as `da`,
  /// or a tag such as `pt-BR`, of which the service keeps only the language.
  /// The service ignores a language it doesn't know.
  final String? language;

  /// An IANA time zone name such as `Europe/Copenhagen`.
  final String? timezone;

  /// Free-form JSON values about the recipient. The backend merges them into
  /// what it has, so leaving a key out doesn't remove it.
  final Map<String, Object?>? metadata;

  /// Returns the fields that are set, keyed by their backend names.
  Map<String, Object?> getPayload() {
    final Map<String, Object?> payload = {};

    if (email != null) {
      payload["email"] = email;
    }

    if (countryCode != null) {
      payload["country"] = countryCode!.toUpperCase();
    }

    if (language != null) {
      payload["language"] = language;
    }

    if (timezone != null) {
      payload["timezone"] = timezone;
    }

    if (metadata != null) {
      payload["metadata"] = metadata;
    }

    return payload;
  }

  /// Creates the optional profile fields sent with the recipient. [countryCode]
  /// must be a two-letter ISO 3166-1 code, in either case.
  RecipientData({this.email, this.countryCode, this.language, this.timezone, this.metadata})
      : assert(countryCode == null || countryCode.length == 2, 'countryCode must be an ISO 3166-1 alpha-2 code such as "DK"');
}

/// Returns [recipientData] with its country, language and time zone filled
/// in from [device] where the app left them null, or [recipientData] itself
/// when [device] is null.
RecipientData? withDeviceLocale(RecipientData? recipientData, LocaleAndTimezone? device) {
  if (device == null) return recipientData;
  return RecipientData(
    email: recipientData?.email,
    countryCode: recipientData?.countryCode ?? device.country,
    language: recipientData?.language ?? device.language,
    timezone: recipientData?.timezone ?? device.timezone,
    metadata: recipientData?.metadata,
  );
}

/// Registers and updates the recipient this device belongs to, keeping its
/// id in the [StateStore].
class RecipientService {
  final BackendClient _client;
  final Uri _baseUrl;
  final StateStore _stateStore;

  final String _applicationId;

  /// Returns the stored recipient id, or null if none is registered yet.
  Future<String?> getRecipientId() async {
    return await _stateStore.getValue(key: recipientSPKey);
  }

  /// Returns the `external_id` the stored recipient was registered with, or
  /// null for an anonymous recipient or none at all.
  Future<String?> getExternalId() async {
    return await _stateStore.getValue(key: recipientExternalIdSPKey);
  }

  /// Returns the id of the recipient an unfinished logout is moving the device
  /// away from, or null if no logout is pending.
  Future<String?> getPendingLogoutRecipientId() async {
    return await _stateStore.getValue(key: pendingLogoutRecipientSPKey);
  }

  /// Stores [recipientId] as the recipient a logout is moving the device away
  /// from, so the logout can be finished later, even after a relaunch, or
  /// clears it when null.
  Future<void> setPendingLogoutRecipientId(String? recipientId) async {
    await _stateStore.setValue(key: pendingLogoutRecipientSPKey, value: recipientId);
  }

  /// Builds the JSON body for the recipient endpoints from [externalId] and
  /// [recipientData], leaving out whatever is null.
  Map<String, Object?> getPayload({String? externalId, RecipientData? recipientData}) {
    Map<String, Object?> payload = {
      "application_id": _applicationId,
    };

    if (externalId != null) {
      payload["external_id"] = externalId;
    }

    if (recipientData != null) {
      payload = {
        ...payload,
        ...recipientData.getPayload()
      };
    }
  
    return payload;
  }

  /// Updates the stored recipient, or registers one if none is stored yet,
  /// with the [externalId] and [recipientData] given.
  ///
  /// If the backend no longer knows the stored recipient, it registers a new
  /// one once (see [reregisterRecipient]), which also forgets the subscription.
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request or can't be reached.
  Future<void> createUpdateRecipient({String? externalId, RecipientData? recipientData}) async {
    String? recipientId = await getRecipientId();
    final payload = getPayload(externalId: externalId, recipientData: recipientData);

    if (recipientId == null) {
      await createRecipient(payload: payload);
      return;
    }

    try {
      await updateRecipient(recipientId: recipientId, payload: payload);
    } on NotificationBackendException catch (error) {
      if (!error.isNotFound) rethrow;
      await reregisterRecipient(externalId: externalId, recipientData: recipientData);
    }
  }

  /// Gives the stored recipient [externalId], sending [recipientData] with it,
  /// and stores the external id. Meant for an anonymous recipient whose user
  /// has just signed in, so the device keeps its recipient and subscription.
  ///
  /// Returns true once the recipient has the external id. Returns false,
  /// storing nothing, when it can't get it: another recipient already has
  /// [externalId], or the backend no longer knows the stored recipient. The
  /// caller should then move the device to that user's recipient instead.
  ///
  /// Throws a [NotificationBackendException] for any other refusal, or if
  /// the backend can't be reached; nothing is stored then either.
  Future<bool> claimRecipient({required String externalId, RecipientData? recipientData}) async {
    final recipientId = await getRecipientId();
    if (recipientId == null) return false;

    try {
      await updateRecipient(
        recipientId: recipientId,
        payload: getPayload(externalId: externalId, recipientData: recipientData),
      );
    } on NotificationBackendException catch (error) {
      if (error.errorCode == 'does_already_exist' || error.isNotFound) return false;
      rethrow;
    }

    await _stateStore.setValue(key: recipientExternalIdSPKey, value: externalId);
    return true;
  }

  /// Forgets the stored recipient and its subscription, registers a new
  /// recipient with [externalId] (or, if null, the external id the stored
  /// recipient had) and [recipientData], and returns its id.
  ///
  /// Used when the backend no longer knows the stored recipient. The backend
  /// deletes a recipient's subscriptions with it, so the subscription id is
  /// cleared too and the device has to be registered again.
  ///
  /// Throws a [NotificationBackendException] if the registration fails.
  Future<String> reregisterRecipient({String? externalId, RecipientData? recipientData}) async {
    final payload = getPayload(externalId: externalId ?? await getExternalId(), recipientData: recipientData);
    await _stateStore.clear();
    return createRecipient(payload: payload);
  }

  /// Registers a recipient with [payload], stores its id and the
  /// `external_id` it was registered with, and returns the id.
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request, can't be reached or answers without a uuid; nothing is stored then.
  Future<String> createRecipient({required Map<String, Object?> payload}) async {
    final response = await _client.send(
      'POST',
      _baseUrl.resolve("sdk/v1/subscriptions/recipients/register/"),
      payload,
      // Without an external id every registration creates a new recipient.
      idempotent: payload["external_id"] != null,
    );

    final uuid = uuidFromResponse(response);
    await _stateStore.setValue(key: recipientSPKey, value: uuid);
    await _stateStore.setValue(key: recipientExternalIdSPKey, value: payload["external_id"] as String?);
    return uuid;
  }

  /// Updates the recipient [recipientId] with [payload].
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request or can't be reached.
  Future<void> updateRecipient({required Map<String, Object?> payload, required String recipientId}) async {
    await _client.send(
      'PUT',
      _baseUrl.resolve("sdk/v1/subscriptions/recipients/$recipientId/update_info/"),
      payload,
      idempotent: true,
    );
  }

  /// Creates a service that registers and updates this device's recipient for
  /// [applicationId] at [baseUrl] over [client], keeping its ids in [stateStore].
  /// [baseUrl] must end with `/` (see `normalizedBaseUrl`).
  RecipientService({required StateStore stateStore, required String applicationId, required Uri baseUrl, required BackendClient client}) : _baseUrl = baseUrl, _applicationId = applicationId, _stateStore = stateStore, _client = client;
}