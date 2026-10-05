import 'package:shared_preferences/shared_preferences.dart';

const String recipientSPKey = "notification_backend_recipient_id";
const String subscriptionSPKey = "notification_backend_subscription_id";
const String lastSeenDeviceTokenSPKey = "notification_backend_last_seen_device_token";

class TokenStore {
  final SharedPreferencesAsync _sharedPreferences = SharedPreferencesAsync();

  Map tokens = {};

  Future<void> load() async {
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
}