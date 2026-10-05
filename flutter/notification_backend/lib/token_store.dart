import 'package:shared_preferences/shared_preferences.dart';

const String recipientSPKey = "notification_backend_recipient_id";
const String subscriptionSPKey = "notification_backend_subscription_id";
const String lastSeenDeviceTokenSPKey = "notification_backend_last_seen_device_token";

/// The `external_id` the stored recipient was registered with, absent for an
/// anonymous recipient.
const String recipientExternalIdSPKey = "notification_backend_recipient_external_id";

/// A fingerprint of the device fields last sent with the subscription, so a
/// change such as a new app version is sent even when the token is the same.
const String lastSentDeviceSPKey = "notification_backend_last_sent_device";

const List<String> _idKeys = [
  recipientSPKey,
  subscriptionSPKey,
  lastSeenDeviceTokenSPKey,
  recipientExternalIdSPKey,
  lastSentDeviceSPKey,
];

/// Which application and backend the stored ids belong to, see [TokenStore.load].
const String scopeSPKey = "notification_backend_scope";

/// Returns the scope that ids registered for [applicationId] on the backend at
/// [baseUrl] are stored under, e.g. `app-id@api.example.com:8000`.
String tokenScope({required String applicationId, required Uri baseUrl}) => "$applicationId@${baseUrl.authority}";

class TokenStore {
  final SharedPreferencesAsync _sharedPreferences = SharedPreferencesAsync();

  Map tokens = {};

  /// Loads the stored ids into memory.
  ///
  /// With a [scope] (see [tokenScope]), ids stored for another application or
  /// backend are cleared first, since that backend doesn't know them. Ids
  /// stored before scopes existed are kept and adopted into [scope].
  Future<void> load({String? scope}) async {
    if (scope != null) {
      final storedScope = await _sharedPreferences.getString(scopeSPKey);
      if (storedScope != null && storedScope != scope) {
        await clear();
      }
      await _sharedPreferences.setString(scopeSPKey, scope);
    }

    tokens = {
      for (final key in _idKeys) key: await _sharedPreferences.getString(key),
    };
  }
  
  Future<String?> getToken({required String key}) async {
    if (tokens.containsKey(key) == true) {
      return tokens[key];
    }

    return await _sharedPreferences.getString(key);
  }

  Future<void> setToken({required String key, String? value}) async {
    if (value != null) {
      await _sharedPreferences.setString(key, value);
    } else {
      await _sharedPreferences.remove(key);
    }

    tokens[key] = value;
  }

  /// Forgets everything stored about the recipient and subscription: their
  /// ids, the recipient's external id and what was last sent.
  Future<void> clear() async {
    for (final key in _idKeys) {
      await setToken(key: key, value: null);
    }
  }
}