import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/token_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_backend.dart';

void main() {
  group('TokenStore', () {
    test('load reads the stored tokens', () async {
      useInMemoryPreferences({
        recipientSPKey: 'recipient',
        subscriptionSPKey: 'subscription',
        lastSeenDeviceTokenSPKey: 'device-token',
      });

      final store = TokenStore();
      await store.load();

      expect(store.tokens, {
        recipientSPKey: 'recipient',
        subscriptionSPKey: 'subscription',
        lastSeenDeviceTokenSPKey: 'device-token',
        recipientExternalIdSPKey: null,
        lastSentDeviceSPKey: null,
      });
    });

    test('load leaves missing tokens as null', () async {
      useInMemoryPreferences();

      final store = TokenStore();
      await store.load();

      expect(await store.getToken(key: recipientSPKey), isNull);
      expect(await store.getToken(key: subscriptionSPKey), isNull);
      expect(await store.getToken(key: lastSeenDeviceTokenSPKey), isNull);
    });

    group('scope', () {
      const storedIds = {
        recipientSPKey: 'recipient',
        subscriptionSPKey: 'subscription',
        lastSeenDeviceTokenSPKey: 'device-token',
      };

      test('keeps the ids stored for the same application and backend', () async {
        useInMemoryPreferences({...storedIds, scopeSPKey: 'app-id@api.example.com'});

        final store = TokenStore();
        await store.load(scope: 'app-id@api.example.com');

        expect(await store.getToken(key: recipientSPKey), 'recipient');
        expect(await store.getToken(key: subscriptionSPKey), 'subscription');
      });

      test('clears the ids stored for another application or backend', () async {
        useInMemoryPreferences({...storedIds, scopeSPKey: 'other-app@api.example.com'});

        final store = TokenStore();
        await store.load(scope: 'app-id@api.example.com');

        expect(store.tokens.values, everyElement(isNull));
        expect(await SharedPreferencesAsync().containsKey(recipientSPKey), isFalse);
        expect(await SharedPreferencesAsync().getString(scopeSPKey), 'app-id@api.example.com');
      });

      test('adopts ids stored before scopes existed', () async {
        useInMemoryPreferences(storedIds);

        final store = TokenStore();
        await store.load(scope: 'app-id@api.example.com');

        expect(await store.getToken(key: recipientSPKey), 'recipient');
        expect(await SharedPreferencesAsync().getString(scopeSPKey), 'app-id@api.example.com');
      });

      test('tokenScope combines the application id with the host and port', () {
        expect(tokenScope(applicationId: 'app-id', baseUrl: Uri.parse('http://localhost:8000/')), 'app-id@localhost:8000');
        expect(tokenScope(applicationId: 'app-id', baseUrl: Uri.parse('https://api.example.com')), 'app-id@api.example.com');
      });
    });

    test('getToken falls back to storage before load', () async {
      useInMemoryPreferences({recipientSPKey: 'recipient'});

      expect(await TokenStore().getToken(key: recipientSPKey), 'recipient');
    });

    test('setToken persists the value', () async {
      useInMemoryPreferences();

      final store = TokenStore();
      await store.setToken(key: recipientSPKey, value: 'recipient');

      expect(await store.getToken(key: recipientSPKey), 'recipient');
      expect(await SharedPreferencesAsync().getString(recipientSPKey), 'recipient');
    });

    test('clear forgets the ids, external id and what was last sent', () async {
      useInMemoryPreferences({
        recipientSPKey: 'recipient',
        subscriptionSPKey: 'subscription',
        lastSeenDeviceTokenSPKey: 'device-token',
        recipientExternalIdSPKey: 'user-1',
        lastSentDeviceSPKey: '{}',
      });

      final store = TokenStore();
      await store.load();
      await store.clear();

      expect(store.tokens.values, everyElement(isNull));
      expect(await SharedPreferencesAsync().getKeys(), isEmpty);
    });

    test('setToken with null removes the value', () async {
      useInMemoryPreferences({recipientSPKey: 'recipient'});

      final store = TokenStore();
      await store.load();
      await store.setToken(key: recipientSPKey, value: null);

      expect(await store.getToken(key: recipientSPKey), isNull);
      expect(await SharedPreferencesAsync().containsKey(recipientSPKey), isFalse);
    });
  });
}
