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

/// The id of the recipient an unfinished logout is moving the device away
/// from. Cleared with the ids, since it only means something for the stored
/// recipient.
const String pendingLogoutRecipientSPKey = "notification_backend_pending_logout_recipient_id";

/// The notification permission last seen on this device, by the names of
/// `NotificationPermission`. Cleared with the ids, so a new subscription
/// reports the permission it starts with.
const String lastPermissionSPKey = "notification_backend_last_permission";

const List<String> _idKeys = [
  recipientSPKey,
  subscriptionSPKey,
  lastSeenDeviceTokenSPKey,
  recipientExternalIdSPKey,
  lastSentDeviceSPKey,
  pendingLogoutRecipientSPKey,
  lastPermissionSPKey,
];

/// Which application and backend the stored ids belong to, see [StateStore.load].
const String scopeSPKey = "notification_backend_scope";

/// Returns the scope that ids registered for [applicationId] on the backend at
/// [baseUrl] are stored under, e.g. `app-id@api.example.com:8000`, or
/// `app-id@example.com/push` for a backend under a path prefix.
String storeScope({required String applicationId, required Uri baseUrl}) {
  final prefix = baseUrl.path.endsWith('/') ? baseUrl.path.substring(0, baseUrl.path.length - 1) : baseUrl.path;
  return "$applicationId@${baseUrl.authority}$prefix";
}

/// Keeps the SDK's state across launches (ids, the external id, what was
/// last sent and the scope) in `SharedPreferencesAsync`, with an in-memory
/// cache of the loaded values.
class StateStore {
  final SharedPreferencesAsync _sharedPreferences = SharedPreferencesAsync();

  final Map<String, String?> _values = {};

  /// Loads the stored ids into memory.
  ///
  /// With a [scope] (see [storeScope]), ids stored for another application or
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

    for (final key in _idKeys) {
      _values[key] = await _sharedPreferences.getString(key);
    }
  }

  /// Returns the value stored under [key], or null if there is none.
  Future<String?> getValue({required String key}) async {
    if (_values.containsKey(key)) {
      return _values[key];
    }

    return await _sharedPreferences.getString(key);
  }

  /// Stores [value] under [key], or removes the key if [value] is null.
  Future<void> setValue({required String key, String? value}) async {
    if (value != null) {
      await _sharedPreferences.setString(key, value);
    } else {
      await _sharedPreferences.remove(key);
    }

    _values[key] = value;
  }

  /// Forgets everything stored about the recipient and subscription: their
  /// ids, the recipient's external id, what was last sent and an unfinished
  /// logout.
  Future<void> clear() async {
    for (final key in _idKeys) {
      await setValue(key: key, value: null);
    }
  }
}