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
