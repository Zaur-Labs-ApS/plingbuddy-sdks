import 'package:shared_preferences/shared_preferences.dart';

const String recipientSPKey = "notification_backend_recipient_id";
const String subscriptionSPKey = "notification_backend_subscription_id";
const String lastSeenDeviceTokenSPKey = "notification_backend_last_seen_device_token";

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
      recipientSPKey: await getToken(key: recipientSPKey),
      subscriptionSPKey: await getToken(key: subscriptionSPKey),
      lastSeenDeviceTokenSPKey: await getToken(key: lastSeenDeviceTokenSPKey),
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

  /// Forgets the stored recipient id, subscription id and last sent token.
  Future<void> clear() async {
    for (final key in [recipientSPKey, subscriptionSPKey, lastSeenDeviceTokenSPKey]) {
      await setToken(key: key, value: null);
    }
  }
}