import 'dart:convert';

import 'package:notification_backend/common.dart';
import 'package:notification_backend/languages.dart';
import 'package:notification_backend/token_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/retry.dart';

class RecipientData {
  final String? email;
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
      payload["country"] = countryCode;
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

  RecipientData({this.email, this.countryCode, this.language, this.timezone, this.metadata});
}

class RecipientService {
  final http.Client _httpClient = RetryClient(http.Client());
  final Uri _baseUrl;
  final TokenStore _tokenStore;

  final String _applicationId;

  Future<String?> getRecipientId() async {
    return await _tokenStore.getToken(key: recipientSPKey);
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

  Future<void> createUpdateRecipient({String? externalId, RecipientData? recipientData}) async {
    String? recipientId = await getRecipientId();
    Map payload = getPayload(externalId: externalId, recipientData: recipientData);

    if (recipientId != null) {
      await updateRecipient(recipientId: recipientId, payload: payload);
    } else {
      await createRecipient(payload: payload);
    }
  }

  Future<String?> createRecipient({required Map payload}) async {
    final http.Response response = await _httpClient.post(
      _baseUrl.resolve("/sdk/v1/subscriptions/recipients/register/"),
      headers: {
        "content-type": "application/json"
      },
      body: jsonEncode(payload)
    );

    String? uuid = getUUIDFromResponse(response);

    if (uuid != null) {
      await _tokenStore.setToken(key: recipientSPKey, value: uuid);
    }
    return uuid;
  }

  Future<bool> updateRecipient({required Map payload, required String recipientId}) async {
    await _httpClient.put(
      _baseUrl.resolve("/sdk/v1/subscriptions/recipients/$recipientId/update_info/"),
      headers: {
        "Content-Type": "application/json"
      },
      body: jsonEncode(payload)
    );

    return true;
  }

  RecipientService({required TokenStore tokenStore, required String applicationId, required Uri baseUrl}) : _baseUrl = baseUrl, _applicationId = applicationId, _tokenStore = tokenStore;
}