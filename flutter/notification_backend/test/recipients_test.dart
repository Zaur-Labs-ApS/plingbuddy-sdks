import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/languages.dart';
import 'package:notification_backend/notification_backend_exception.dart';
import 'package:notification_backend/recipients.dart';
import 'package:notification_backend/token_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_backend.dart';

const applicationId = 'app-id';
final baseUrl = Uri.parse('https://notifications.example.com');

void main() {
  group('RecipientData', () {
    test('payload is empty when nothing is set', () {
      expect(RecipientData().getPayload(), isEmpty);
    });

    test('payload includes every field that is set', () {
      final data = RecipientData(
        email: 'jane@example.com',
        countryCode: 'DK',
        timezone: 'Europe/Copenhagen',
        metadata: {'plan': 'pro'},
      );

      expect(data.getPayload(), {
        'email': 'jane@example.com',
        'country': 'DK',
        'timezone': 'Europe/Copenhagen',
        'metadata': {'plan': 'pro'},
      });
    });

    test('payload sends the country code in upper case', () {
      expect(RecipientData(countryCode: 'dk').getPayload(), {'country': 'DK'});
    });

    test('rejects country codes that are not two letters', () {
      expect(() => RecipientData(countryCode: 'DNK'), throwsA(isA<AssertionError>()));
    });

    test(
      'payload sends the language code',
      () {
        expect(RecipientData(language: Languages.da).getPayload(), {'language': 'da'});
      },
    );
  });

  group('RecipientService', () {
    late FakeBackend backend;
    late TokenStore tokenStore;
    late RecipientService service;

    Future<void> setUpService([Map<String, String> storedTokens = const {}]) async {
      useInMemoryPreferences(storedTokens);
      backend = FakeBackend();
      tokenStore = TokenStore();
      await tokenStore.load();
      service = await backend.run(() async =>
          RecipientService(tokenStore: tokenStore, applicationId: applicationId, baseUrl: baseUrl));
    }

    group('getPayload', () {
      setUp(setUpService);

      test('always includes the application id', () {
        expect(service.getPayload(), {'application_id': applicationId});
      });

      test('includes the external id when given', () {
        expect(service.getPayload(externalId: 'user-1'), {
          'application_id': applicationId,
          'external_id': 'user-1',
        });
      });

      test('merges in the recipient data', () {
        final payload = service.getPayload(
          externalId: 'user-1',
          recipientData: RecipientData(email: 'jane@example.com'),
        );

        expect(payload, {
          'application_id': applicationId,
          'external_id': 'user-1',
          'email': 'jane@example.com',
        });
      });
    });

    group('createUpdateRecipient', () {
      test('registers a new recipient when none is stored', () async {
        await setUpService();

        await service.createUpdateRecipient(externalId: 'user-1');

        final register = backend.requestsTo('POST', '/sdk/v1/subscriptions/recipients/register/');
        expect(register, hasLength(1));
        expect(register.single.url.host, 'notifications.example.com');
        expect(register.single.headers['content-type'], startsWith('application/json'));
        expect(register.single.body, {'application_id': applicationId, 'external_id': 'user-1'});
        expect(backend.requestsTo('PUT', ''), isEmpty);
      });

      test('stores the new recipient id', () async {
        await setUpService();

        await service.createUpdateRecipient();

        expect(await service.getRecipientId(), 'recipient-uuid');
        expect(await SharedPreferencesAsync().getString(recipientSPKey), 'recipient-uuid');
      });

      test('updates the stored recipient instead of registering', () async {
        await setUpService({recipientSPKey: 'existing-recipient'});

        await service.createUpdateRecipient(
          externalId: 'user-1',
          recipientData: RecipientData(email: 'jane@example.com'),
        );

        final update = backend.requestsTo(
            'PUT', '/sdk/v1/subscriptions/recipients/existing-recipient/update_info/');
        expect(update, hasLength(1));
        expect(update.single.body, {
          'application_id': applicationId,
          'external_id': 'user-1',
          'email': 'jane@example.com',
        });
        expect(backend.requestsTo('POST', ''), isEmpty);
      });
    });

    group('createRecipient', () {
      test('returns the uuid from the backend', () async {
        await setUpService();

        expect(await service.createRecipient(payload: {'application_id': applicationId}), 'recipient-uuid');
      });

      test('accepts 200 for an existing recipient', () async {
        await setUpService();
        backend.registerStatus = 200;

        expect(await service.createRecipient(payload: {'application_id': applicationId}), 'recipient-uuid');
        expect(await service.getRecipientId(), 'recipient-uuid');
      });

      test('throws and stores nothing when the backend returns no uuid', () async {
        await setUpService();
        backend.answer('POST', '/recipients/register/', () => FakeBackend.json(201, {}));

        await expectLater(
          service.createRecipient(payload: {'application_id': applicationId}),
          throwsA(isA<NotificationBackendException>()),
        );
        expect(await service.getRecipientId(), isNull);
      });

      test('throws the keyed error when the application is unknown', () async {
        await setUpService();
        backend.answer('POST', '/recipients/register/',
            () => FakeBackend.json(400, {'application_id': ['Invalid pk "app-id" - object does not exist.']}));

        await expectLater(
          service.createRecipient(payload: {'application_id': applicationId}),
          throwsA(isA<NotificationBackendException>()
              .having((exception) => exception.hasErrorFor('application_id'), 'hasErrorFor', isTrue)),
        );
        expect(await service.getRecipientId(), isNull);
      });
    });

    group('updateRecipient', () {
      test('throws when the backend does not know the recipient', () async {
        await setUpService({recipientSPKey: 'deleted-recipient'});
        backend.answer('PUT', '/update_info/', () => FakeBackend.json(404, {'detail': 'Not found.'}));

        await expectLater(
          service.createUpdateRecipient(),
          throwsA(isA<NotificationBackendException>().having((exception) => exception.isNotFound, 'isNotFound', isTrue)),
        );
      });

      test('throws when the backend cannot be reached', () async {
        await setUpService({recipientSPKey: 'existing-recipient'});
        backend.answer('PUT', '/update_info/', FakeBackend.networkError);

        await expectLater(
          service.createUpdateRecipient(),
          throwsA(isA<NotificationBackendException>().having((exception) => exception.statusCode, 'statusCode', isNull)),
        );
      });
    });
  });
}
