import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';
import 'package:notification_backend/src/recipients.dart';
import 'package:notification_backend/src/state_store.dart';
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

    test('payload sends the language as given', () {
      expect(RecipientData(language: 'da').getPayload(), {'language': 'da'});
      expect(RecipientData(language: 'pt-BR').getPayload(), {'language': 'pt-BR'});
    });
  });

  group('withDeviceLocale', () {
    const device = LocaleAndTimezone(language: 'da-DK', country: 'DK', timezone: 'Europe/Copenhagen');

    test('fills in the fields the app left null', () {
      final data = withDeviceLocale(RecipientData(email: 'jane@example.com', metadata: {'plan': 'pro'}), device);

      expect(data!.getPayload(), {
        'email': 'jane@example.com',
        'country': 'DK',
        'language': 'da-DK',
        'timezone': 'Europe/Copenhagen',
        'metadata': {'plan': 'pro'},
      });
    });

    test("keeps the app's own values", () {
      final data = withDeviceLocale(RecipientData(countryCode: 'SE', language: 'sv', timezone: 'Europe/Stockholm'), device);

      expect(data!.getPayload(), {'country': 'SE', 'language': 'sv', 'timezone': 'Europe/Stockholm'});
    });

    test('fills in each field on its own', () {
      final data = withDeviceLocale(RecipientData(language: 'en'), device);

      expect(data!.getPayload(), {'country': 'DK', 'language': 'en', 'timezone': 'Europe/Copenhagen'});
    });

    test('uses only the device values without recipient data', () {
      expect(withDeviceLocale(null, device)!.getPayload(), {
        'country': 'DK',
        'language': 'da-DK',
        'timezone': 'Europe/Copenhagen',
      });
    });

    test('leaves out what the device has none of', () {
      final data = withDeviceLocale(null, const LocaleAndTimezone(timezone: 'Europe/Oslo'));

      expect(data!.getPayload(), {'timezone': 'Europe/Oslo'});
    });

    test('returns the recipient data unchanged without device values', () {
      final data = RecipientData(email: 'jane@example.com');

      expect(withDeviceLocale(data, null), same(data));
      expect(withDeviceLocale(null, null), isNull);
    });
  });

  group('RecipientService', () {
    late FakeBackend backend;
    late StateStore stateStore;
    late RecipientService service;

    Future<void> setUpService([Map<String, String> storedTokens = const {}]) async {
      useInMemoryPreferences(storedTokens);
      backend = FakeBackend();
      stateStore = StateStore();
      await stateStore.load();
      service = RecipientService(
        stateStore: stateStore,
        applicationId: applicationId,
        baseUrl: baseUrl,
        client: backend.backendClient(),
      );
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

      test('stores the external id the recipient was registered with', () async {
        await setUpService();

        await service.createUpdateRecipient(externalId: 'user-1');
        expect(await service.getExternalId(), 'user-1');

        await service.reregisterRecipient();
        expect(await service.getExternalId(), 'user-1', reason: 'falls back to the stored external id');
        expect(backend.requestsTo('POST', '/recipients/register/').last.body['external_id'], 'user-1');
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

    group('retries', () {
      test('does not repeat an anonymous registration that may have reached the backend', () async {
        await setUpService();
        backend.answer('POST', '/recipients/register/', FakeBackend.networkError, times: 1);

        await expectLater(service.createUpdateRecipient(), throwsA(isA<NotificationBackendException>()));
        expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(1));
        expect(await service.getRecipientId(), isNull);
      });

      test('repeats a registration with an external id, which the backend matches', () async {
        await setUpService();
        backend.answer('POST', '/recipients/register/', FakeBackend.networkError, times: 1);

        await service.createUpdateRecipient(externalId: 'user-1');

        expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(2));
        expect(await service.getRecipientId(), 'recipient-uuid');
      });

      test('repeats an update', () async {
        await setUpService({recipientSPKey: 'existing-recipient'});
        backend.answer('PUT', '/update_info/', () => FakeBackend.json(504, {}), times: 1);

        await service.createUpdateRecipient();

        expect(backend.requestsTo('PUT', '/update_info/'), hasLength(2));
      });
    });

    group('claimRecipient', () {
      const anonymousRecipient = {recipientSPKey: 'anonymous-recipient'};

      test('gives the stored recipient the external id and stores it', () async {
        await setUpService(anonymousRecipient);

        final claimed = await service.claimRecipient(externalId: 'user-1', recipientData: RecipientData(email: 'jane@example.com'));

        expect(claimed, isTrue);
        final update = backend.requestsTo('PUT', '/recipients/anonymous-recipient/update_info/');
        expect(update.single.body, {'application_id': applicationId, 'external_id': 'user-1', 'email': 'jane@example.com'});
        expect(backend.requestsTo('POST', ''), isEmpty);
        expect(await service.getExternalId(), 'user-1');
        expect(await service.getRecipientId(), 'anonymous-recipient');
      });

      final unclaimable = {
        'another recipient has the external id': () => FakeBackend.json(400, {
              'error': 'The supplied external_id does already exist on the application.',
              'error_code': 'does_already_exist',
            }),
        'the backend no longer knows the recipient': () => FakeBackend.json(404, {'detail': 'Not found.'}),
      };
      for (final MapEntry(key: reason, value: respond) in unclaimable.entries) {
        test('returns false and stores nothing when $reason', () async {
          await setUpService(anonymousRecipient);
          backend.answer('PUT', '/update_info/', respond);

          expect(await service.claimRecipient(externalId: 'user-1'), isFalse);

          expect(backend.requestsTo('POST', ''), isEmpty);
          expect(await service.getExternalId(), isNull);
          expect(await service.getRecipientId(), 'anonymous-recipient');
        });
      }

      final failures = {
        'cannot be reached': FakeBackend.networkError,
        'fails': () => FakeBackend.json(500, {}),
      };
      for (final MapEntry(key: reason, value: respond) in failures.entries) {
        test('throws and stores nothing when the backend $reason', () async {
          await setUpService(anonymousRecipient);
          backend.answer('PUT', '/update_info/', respond);

          await expectLater(service.claimRecipient(externalId: 'user-1'), throwsA(isA<NotificationBackendException>()));

          expect(await service.getExternalId(), isNull);
        });
      }
    });

    group('updateRecipient', () {
      const deletedRecipient = {
        recipientSPKey: 'deleted-recipient',
        subscriptionSPKey: 'deleted-subscription',
        lastSeenDeviceTokenSPKey: 'device-token',
      };

      test('registers a new recipient when the backend no longer knows it', () async {
        await setUpService(deletedRecipient);
        backend.answer('PUT', '/update_info/', () => FakeBackend.json(404, {'detail': 'Not found.'}));

        await service.createUpdateRecipient(externalId: 'user-1');

        final register = backend.requestsTo('POST', '/recipients/register/');
        expect(register.single.body, {'application_id': applicationId, 'external_id': 'user-1'});
        expect(await service.getRecipientId(), 'recipient-uuid');
        // The backend deleted the subscription along with the recipient.
        expect(await stateStore.getValue(key: subscriptionSPKey), isNull);
        expect(await stateStore.getValue(key: lastSeenDeviceTokenSPKey), isNull);
      });

      test('registers only once when the new registration fails too', () async {
        await setUpService(deletedRecipient);
        backend.answer('PUT', '/update_info/', () => FakeBackend.json(404, {'detail': 'Not found.'}));
        backend.answer('POST', '/recipients/register/', () => FakeBackend.json(500, {}));

        await expectLater(service.createUpdateRecipient(), throwsA(isA<NotificationBackendException>()));
        expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(1));
        expect(await service.getRecipientId(), isNull);
      });

      test('does not re-register when the application id is unknown', () async {
        await setUpService(deletedRecipient);
        backend.answer('PUT', '/update_info/',
            () => FakeBackend.json(400, {'application_id': ['Invalid pk "app-id" - object does not exist.']}));

        await expectLater(
          service.createUpdateRecipient(),
          throwsA(isA<NotificationBackendException>()
              .having((exception) => exception.isInvalidApplication, 'isInvalidApplication', isTrue)),
        );
        expect(backend.requestsTo('POST', ''), isEmpty);
        expect(await service.getRecipientId(), 'deleted-recipient');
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
