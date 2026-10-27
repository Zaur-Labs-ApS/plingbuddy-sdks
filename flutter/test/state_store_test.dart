import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/src/state_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_backend.dart';

const _allKeys = [
  recipientSPKey,
  subscriptionSPKey,
  lastSeenDeviceTokenSPKey,
  recipientExternalIdSPKey,
  lastSentDeviceSPKey,
  pendingLogoutRecipientSPKey,
];

Future<List<String?>> _allValues(StateStore store) async =>
    [for (final key in _allKeys) await store.getValue(key: key)];

void main() {
  group('StateStore', () {
    test('load reads the stored values into memory', () async {
      useInMemoryPreferences({
        recipientSPKey: 'recipient',
        subscriptionSPKey: 'subscription',
        lastSeenDeviceTokenSPKey: 'device-token',
      });

      final store = StateStore();
      await store.load();
      await SharedPreferencesAsync().setString(recipientSPKey, 'changed elsewhere');

      expect(await _allValues(store), ['recipient', 'subscription', 'device-token', null, null, null]);
    });

    test('load leaves missing values as null', () async {
      useInMemoryPreferences();

      final store = StateStore();
      await store.load();

      expect(await store.getValue(key: recipientSPKey), isNull);
      expect(await store.getValue(key: subscriptionSPKey), isNull);
      expect(await store.getValue(key: lastSeenDeviceTokenSPKey), isNull);
    });

    group('scope', () {
      const storedIds = {
        recipientSPKey: 'recipient',
        subscriptionSPKey: 'subscription',
        lastSeenDeviceTokenSPKey: 'device-token',
        pendingLogoutRecipientSPKey: 'recipient',
      };

      test('keeps the ids stored for the same application and backend', () async {
        useInMemoryPreferences({...storedIds, scopeSPKey: 'app-id@api.example.com'});

        final store = StateStore();
        await store.load(scope: 'app-id@api.example.com');

        expect(await store.getValue(key: recipientSPKey), 'recipient');
        expect(await store.getValue(key: subscriptionSPKey), 'subscription');
      });

      test('clears the ids stored for another application or backend', () async {
        useInMemoryPreferences({...storedIds, scopeSPKey: 'other-app@api.example.com'});

        final store = StateStore();
        await store.load(scope: 'app-id@api.example.com');

        expect(await _allValues(store), everyElement(isNull));
        expect(await SharedPreferencesAsync().containsKey(recipientSPKey), isFalse);
        expect(await SharedPreferencesAsync().getString(scopeSPKey), 'app-id@api.example.com');
      });

      test('adopts ids stored before scopes existed', () async {
        useInMemoryPreferences(storedIds);

        final store = StateStore();
        await store.load(scope: 'app-id@api.example.com');

        expect(await store.getValue(key: recipientSPKey), 'recipient');
        expect(await SharedPreferencesAsync().getString(scopeSPKey), 'app-id@api.example.com');
      });

      test('tokenScope combines the application id with the host and port', () {
        expect(storeScope(applicationId: 'app-id', baseUrl: Uri.parse('http://localhost:8000/')), 'app-id@localhost:8000');
        expect(storeScope(applicationId: 'app-id', baseUrl: Uri.parse('https://api.example.com/')), 'app-id@api.example.com');
        expect(storeScope(applicationId: 'app-id', baseUrl: Uri.parse('https://example.com/push/')), 'app-id@example.com/push');
      });
    });

    test('getToken falls back to storage before load', () async {
      useInMemoryPreferences({recipientSPKey: 'recipient'});

      expect(await StateStore().getValue(key: recipientSPKey), 'recipient');
    });

    test('setToken persists the value', () async {
      useInMemoryPreferences();

      final store = StateStore();
      await store.setValue(key: recipientSPKey, value: 'recipient');

      expect(await store.getValue(key: recipientSPKey), 'recipient');
      expect(await SharedPreferencesAsync().getString(recipientSPKey), 'recipient');
    });

    test('clear forgets the ids, external id, what was last sent and a pending logout', () async {
      useInMemoryPreferences({
        recipientSPKey: 'recipient',
        subscriptionSPKey: 'subscription',
        lastSeenDeviceTokenSPKey: 'device-token',
        recipientExternalIdSPKey: 'user-1',
        lastSentDeviceSPKey: '{}',
        pendingLogoutRecipientSPKey: 'recipient',
      });

      final store = StateStore();
      await store.load();
      await store.clear();

      expect(await _allValues(store), everyElement(isNull));
      expect(await SharedPreferencesAsync().getKeys(), isEmpty);
    });

    test('setToken with null removes the value', () async {
      useInMemoryPreferences({recipientSPKey: 'recipient'});

      final store = StateStore();
      await store.load();
      await store.setValue(key: recipientSPKey, value: null);

      expect(await store.getValue(key: recipientSPKey), isNull);
      expect(await SharedPreferencesAsync().containsKey(recipientSPKey), isFalse);
    });
  });
}
