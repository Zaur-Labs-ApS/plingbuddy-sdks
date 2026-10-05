import 'package:notification_backend/src/backend_client.dart';
import 'package:notification_backend/src/common.dart';
import 'package:notification_backend/src/languages.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';
import 'package:notification_backend/src/state_store.dart';

class RecipientData {
  final String? email;

  /// ISO 3166-1 alpha-2 country code such as `DK`. Sent in upper case, which
  /// is the only form the backend accepts.
  final String? countryCode;
  final Languages? language;
  final String? timezone;
  final Map? metadata;

  Map getPayload() {
    Map payload = {};

    if (email != null) {
      payload["email"] = email;
    }

    if (countryCode != null) {
      payload["country"] = countryCode!.toUpperCase();
    }

    if (language != null) {
      payload["language"] = language?.name;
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

class RecipientService {
  final BackendClient _client;
  final Uri _baseUrl;
  final StateStore _stateStore;

  final String _applicationId;

  Future<String?> getRecipientId() async {
    return await _stateStore.getValue(key: recipientSPKey);
  }

  /// Returns the `external_id` the stored recipient was registered with, or
  /// null for an anonymous recipient or none at all.
  Future<String?> getExternalId() async {
    return await _stateStore.getValue(key: recipientExternalIdSPKey);
  }

  Map getPayload({String? externalId, RecipientData? recipientData}) {
    Map payload = {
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
    Map payload = getPayload(externalId: externalId, recipientData: recipientData);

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
  Future<String> createRecipient({required Map payload}) async {
    final response = await _client.send(
      'POST',
      _baseUrl.resolve("/sdk/v1/subscriptions/recipients/register/"),
      payload,
      // Without an external id every registration creates a new recipient.
      idempotent: payload["external_id"] != null,
    );

    final uuid = uuidFromResponse(response);
    await _stateStore.setValue(key: recipientSPKey, value: uuid);
    await _stateStore.setValue(key: recipientExternalIdSPKey, value: payload["external_id"]);
    return uuid;
  }

  /// Updates the recipient [recipientId] with [payload].
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// request or can't be reached.
  Future<void> updateRecipient({required Map payload, required String recipientId}) async {
    await _client.send(
      'PUT',
      _baseUrl.resolve("/sdk/v1/subscriptions/recipients/$recipientId/update_info/"),
      payload,
      idempotent: true,
    );
  }

  /// Creates a service that registers and updates this device's recipient for
  /// [applicationId] at [baseUrl] over [client], keeping its ids in [stateStore].
  RecipientService({required StateStore stateStore, required String applicationId, required Uri baseUrl, required BackendClient client}) : _baseUrl = baseUrl, _applicationId = applicationId, _stateStore = stateStore, _client = client;
}