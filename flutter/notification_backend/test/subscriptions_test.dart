import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';
import 'package:notification_backend/src/subscriptions.dart';
import 'package:notification_backend/src/state_store.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_backend.dart';

const applicationId = 'app-id';
final baseUrl = Uri.parse('https://notifications.example.com');
final packageInfo = PackageInfo(
  appName: 'Example',
  packageName: 'dk.zaur.example',
  version: '1.2.3',
  buildNumber: '45',
);

void main() {
  group('SubscriptionData', () {
    test('payload is empty when nothing is set', () {
      expect(SubscriptionData().getPayload(), isEmpty);
    });

    test('payload includes the device properties', () {
      final data = SubscriptionData(deviceProperties: {'model': 'Pixel 9'});
      expect(data.getPayload(), {'device_properties': {'model': 'Pixel 9'}});
    });
  });

  group('SubscriptionService', () {
    late FakeBackend backend;
    late StateStore stateStore;
    late SubscriptionService service;

    Future<void> setUpService([Map<String, String> storedTokens = const {}]) async {
      useInMemoryPreferences(storedTokens);
      backend = FakeBackend();
      stateStore = StateStore();
      await stateStore.load();
      service = SubscriptionService(
        stateStore: stateStore,
        applicationId: applicationId,
        baseUrl: baseUrl,
        packageInfo: packageInfo,
        operatingSystemVersion: '17.5',
        client: backend.backendClient(),
      );
    }

    void overridePlatform(TargetPlatform platform) {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
    }

    test('uses Firebase on Android', () async {
      await setUpService();
      overridePlatform(TargetPlatform.android);

      expect(service.getProviderByPlatform(), 'firebase');
      expect(service.getUpdatePayload()['operating_system'], 'android');
    });

    test('uses APNs on iOS', () async {
      await setUpService();
      overridePlatform(TargetPlatform.iOS);

      expect(service.getProviderByPlatform(), 'apple');
      expect(service.getUpdatePayload()['operating_system'], 'ios');
    });

    test('refuses platforms the backend has no provider for', () async {
      await setUpService();
      overridePlatform(TargetPlatform.linux);

      expect(service.getProviderByPlatform, throwsUnsupportedError);
      expect(() => service.getRegisterPayload(recipientId: 'recipient'), throwsUnsupportedError);
    });

    test('getLastSeenToken returns the stored device token', () async {
      await setUpService({lastSeenDeviceTokenSPKey: 'device-token'});

      expect(await service.getLastSeenToken(), 'device-token');
    });

    test('getLastSeenToken is null before subscribing', () async {
      await setUpService();

      expect(await service.getLastSeenToken(), isNull);
    });

    group('payloads', () {
      setUp(setUpService);

      test('register payload describes the recipient, provider, device and token', () {
        // flutter_test reports Android as the default target platform.
        expect(service.getRegisterPayload(recipientId: 'recipient', token: 'device-token'), {
          'application_id': applicationId,
          'recipient_id': 'recipient',
          'provider': 'firebase',
          'provider_token': 'device-token',
          'is_subscribed': true,
          'app_version': '1.2.3',
          'operating_system': 'android',
          'operating_system_version': '17.5',
        });
      });

      test('update payload leaves out the recipient and provider the backend ignores', () {
        expect(service.getUpdatePayload(token: 'device-token'), {
          'application_id': applicationId,
          'provider_token': 'device-token',
          'is_subscribed': true,
          'app_version': '1.2.3',
          'operating_system': 'android',
          'operating_system_version': '17.5',
        });
      });

      SubscriptionService serviceWithVersions({required String appVersion, required String operatingSystemVersion}) {
        return SubscriptionService(
          stateStore: stateStore,
          applicationId: applicationId,
          baseUrl: baseUrl,
          packageInfo: PackageInfo(
            appName: 'Example',
            packageName: 'dk.zaur.example',
            version: appVersion,
            buildNumber: '45',
          ),
          operatingSystemVersion: operatingSystemVersion,
          client: backend.backendClient(),
        );
      }

      test('cuts the version fields to the backend limit', () {
        final payload = serviceWithVersions(appVersion: '1' * 256, operatingSystemVersion: '2' * 300)
            .getUpdatePayload();

        expect(payload['app_version'], '1' * 255);
        expect(payload['operating_system_version'], '2' * 255);
      });

      test('keeps version fields at the limit unchanged', () {
        final payload = serviceWithVersions(appVersion: '1' * 255, operatingSystemVersion: '2' * 255)
            .getUpdatePayload();

        expect(payload['app_version'], '1' * 255);
        expect(payload['operating_system_version'], '2' * 255);
      });

      test('is unsubscribed without a token', () {
        final payload = service.getRegisterPayload(recipientId: 'recipient');

        expect(payload['provider_token'], isNull);
        expect(payload['is_subscribed'], isFalse);
      });

      test('merges in the subscription data', () {
        final payload = service.getRegisterPayload(
          recipientId: 'recipient',
          subscriptionData: SubscriptionData(deviceProperties: {'model': 'Pixel 9'}),
        );

        expect(payload['device_properties'], {'model': 'Pixel 9'});
      });
    });

    group('createUpdateSubscription', () {
      test('registers a new subscription when none is stored', () async {
        await setUpService();

        await service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token');

        final register = backend.requestsTo('POST', '/sdk/v1/subscriptions/register/');
        expect(register, hasLength(1));
        expect(register.single.url.host, 'notifications.example.com');
        expect(register.single.headers['content-type'], startsWith('application/json'));
        expect(register.single.body['recipient_id'], 'recipient');
        expect(register.single.body['provider_token'], 'device-token');
        expect(backend.requestsTo('PUT', ''), isEmpty);
      });

      test('stores the subscription id and last seen token', () async {
        await setUpService();

        await service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token');

        expect(await service.getSubscriptionId(), 'subscription-uuid');
        expect(await stateStore.getValue(key: lastSeenDeviceTokenSPKey), 'device-token');
        expect(await SharedPreferencesAsync().getString(subscriptionSPKey), 'subscription-uuid');
      });

      test('updates the stored subscription instead of registering', () async {
        await setUpService({subscriptionSPKey: 'existing-subscription'});

        await service.createUpdateSubscription(recipientId: 'recipient', token: 'new-token');

        final update = backend.requestsTo('PUT', '/sdk/v1/subscriptions/existing-subscription/update_info/');
        expect(update, hasLength(1));
        expect(update.single.body['provider_token'], 'new-token');
        expect(update.single.body['is_subscribed'], isTrue);
        expect(update.single.body, isNot(contains('recipient_id')));
        expect(update.single.body, isNot(contains('provider')));
        expect(backend.requestsTo('POST', ''), isEmpty);
        expect(await stateStore.getValue(key: lastSeenDeviceTokenSPKey), 'new-token');
      });

      test('clears the last seen token when unsubscribing', () async {
        await setUpService({
          subscriptionSPKey: 'existing-subscription',
          lastSeenDeviceTokenSPKey: 'old-token',
        });

        await service.createUpdateSubscription(recipientId: 'recipient', token: null);

        expect(backend.requestsTo('PUT', '').single.body['is_subscribed'], isFalse);
        expect(await stateStore.getValue(key: lastSeenDeviceTokenSPKey), isNull);
        expect(await SharedPreferencesAsync().containsKey(lastSeenDeviceTokenSPKey), isFalse);
      });

      test('accepts 200 when the backend already knows the token', () async {
        await setUpService();
        backend.registerStatus = 200;

        await service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token');

        expect(await service.getSubscriptionId(), 'subscription-uuid');
        expect(await service.getLastSeenToken(), 'device-token');
      });

      test('keeps the last seen token when the update is refused', () async {
        await setUpService({
          subscriptionSPKey: 'existing-subscription',
          lastSeenDeviceTokenSPKey: 'old-token',
        });
        backend.answer('PUT', '/update_info/', () => FakeBackend.json(400, {'app_version': ['Too long.']}));

        await expectLater(
          service.createUpdateSubscription(recipientId: 'recipient', token: 'new-token'),
          throwsA(isA<NotificationBackendException>()),
        );
        expect(backend.requestsTo('POST', ''), isEmpty);
        expect(await service.getLastSeenToken(), 'old-token');
      });
    });

    group('retries', () {
      test('does not repeat a registration without a token that may have reached the backend', () async {
        await setUpService();
        backend.answer('POST', '/subscriptions/register/', FakeBackend.networkError, times: 1);

        await expectLater(
          service.createUpdateSubscription(recipientId: 'recipient', token: null),
          throwsA(isA<NotificationBackendException>()),
        );
        expect(backend.requestsTo('POST', '/subscriptions/register/'), hasLength(1));
      });

      test('repeats a registration with a token, which the backend matches', () async {
        await setUpService();
        backend.answer('POST', '/subscriptions/register/', FakeBackend.networkError, times: 1);

        await service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token');

        expect(backend.requestsTo('POST', '/subscriptions/register/'), hasLength(2));
        expect(await service.getSubscriptionId(), 'subscription-uuid');
      });

      test('repeats an update', () async {
        await setUpService({subscriptionSPKey: 'existing-subscription'});
        backend.answer('PUT', '/update_info/', () => FakeBackend.json(502, {}), times: 1);

        await service.createUpdateSubscription(recipientId: 'recipient', token: null);

        expect(backend.requestsTo('PUT', '/update_info/'), hasLength(2));
      });
    });

    group('environment', () {
      SubscriptionService serviceWith(String? environment) => SubscriptionService(
            stateStore: stateStore,
            applicationId: applicationId,
            baseUrl: baseUrl,
            packageInfo: packageInfo,
            operatingSystemVersion: '17.5',
            environment: environment,
            client: backend.backendClient(),
          );

      test('is sent with both payloads when given', () async {
        await setUpService();
        final service = serviceWith('sandbox');

        expect(service.getUpdatePayload()['environment'], 'sandbox');
        expect(service.getRegisterPayload(recipientId: 'recipient')['environment'], 'sandbox');
      });

      test('is left out when there is none', () async {
        await setUpService();
        final payload = serviceWith(null).getUpdatePayload();

        expect(payload, isNot(contains('environment')));
        expect(payload, isNot(contains('provider_data')));
      });

      test('is part of what isUpToDate compares', () async {
        await setUpService();
        overridePlatform(TargetPlatform.iOS);
        await serviceWith('sandbox').createUpdateSubscription(recipientId: 'recipient', token: 'device-token');

        expect(await serviceWith('sandbox').isUpToDate(token: 'device-token'), isTrue);
        expect(await serviceWith('production').isUpToDate(token: 'device-token'), isFalse);
      });

      test('an unsupported value is refused on register and nothing is stored', () async {
        await setUpService();
        overridePlatform(TargetPlatform.iOS);

        await expectLater(
          serviceWith('staging').createUpdateSubscription(recipientId: 'recipient', token: 'device-token'),
          throwsA(isA<NotificationBackendException>().having((error) => error.hasErrorFor('environment'), 'environment error', isTrue)),
        );
        expect(await stateStore.getValue(key: subscriptionSPKey), isNull);
      });
    });

    group('apnsEnvironmentFor', () {
      test('maps the development entitlement to sandbox', () {
        expect(apnsEnvironmentFor('development'), 'sandbox');
      });

      test('keeps production', () {
        expect(apnsEnvironmentFor('production'), 'production');
      });

      test('falls back to production for a missing or unknown entitlement', () {
        expect(apnsEnvironmentFor(null), 'production');
        expect(apnsEnvironmentFor('staging'), 'production');
      });
    });

    group('isUpToDate', () {
      test('is false before anything was sent', () async {
        await setUpService({subscriptionSPKey: 'existing-subscription', lastSeenDeviceTokenSPKey: 'device-token'});

        expect(await service.isUpToDate(token: 'device-token'), isFalse);
      });

      test('is true after registering or updating with the same token and device', () async {
        await setUpService();
        await service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token');
        expect(await service.isUpToDate(token: 'device-token'), isTrue);

        await service.createUpdateSubscription(recipientId: 'recipient', token: null);
        expect(await service.isUpToDate(token: null), isTrue);
      });

      test('is false when the token or device fields changed', () async {
        await setUpService();
        await service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token');

        expect(await service.isUpToDate(token: 'rotated-token'), isFalse);
        expect(
          await service.isUpToDate(
            token: 'device-token',
            subscriptionData: SubscriptionData(deviceProperties: {'model': 'Pixel 9'}),
          ),
          isFalse,
        );
      });
    });

    group('moveToRecipient', () {
      test('registers the token under the new recipient instead of updating', () async {
        await setUpService({subscriptionSPKey: 'existing-subscription', lastSeenDeviceTokenSPKey: 'device-token'});
        backend.registerStatus = 200;
        backend.subscriptionUuid = 'existing-subscription';

        await service.moveToRecipient(recipientId: 'new-recipient', token: 'device-token');

        expect(backend.requestsTo('PUT', ''), isEmpty);
        final register = backend.requestsTo('POST', '/subscriptions/register/');
        expect(register.single.body['recipient_id'], 'new-recipient');
        expect(register.single.body['provider_token'], 'device-token');
        expect(await service.getSubscriptionId(), 'existing-subscription');
      });
    });

    group('recovery', () {
      const storedSubscription = {
        subscriptionSPKey: 'existing-subscription',
        lastSeenDeviceTokenSPKey: 'old-token',
      };
      final recipientNotFound = FakeBackend.json(400, {'recipient_id': ['Recipient not found.']});

      test('registers again when the backend no longer knows the subscription', () async {
        await setUpService(storedSubscription);
        backend.answer('PUT', '/update_info/', () => FakeBackend.json(404, {'detail': 'Not found.'}));

        await service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token');

        final register = backend.requestsTo('POST', '/subscriptions/register/');
        expect(register.single.body['recipient_id'], 'recipient');
        expect(register.single.body['provider_token'], 'device-token');
        expect(await service.getSubscriptionId(), 'subscription-uuid');
        expect(await service.getLastSeenToken(), 'device-token');
      });

      test('adopts the subscription that already has the token', () async {
        await setUpService(storedSubscription);
        backend.answer('PUT', '/update_info/',
            () => FakeBackend.json(400, {'provider_token': 'Provider token is invalid.'}));
        backend.subscriptionUuid = 'subscription-with-token';
        backend.registerStatus = 200;

        await service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token');

        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['provider_token'], 'device-token');
        expect(await service.getSubscriptionId(), 'subscription-with-token');
      });

      test('registers under a new recipient when the backend no longer knows the recipient', () async {
        await setUpService();
        backend.answer('POST', '/subscriptions/register/', () => recipientNotFound, times: 1);
        var reregisterCalls = 0;

        await service.createUpdateSubscription(
          recipientId: 'deleted-recipient',
          token: 'device-token',
          reregisterRecipient: () async {
            reregisterCalls++;
            return 'new-recipient';
          },
        );

        final register = backend.requestsTo('POST', '/subscriptions/register/');
        expect(register.map((request) => request.body['recipient_id']), ['deleted-recipient', 'new-recipient']);
        expect(reregisterCalls, 1);
        expect(await service.getSubscriptionId(), 'subscription-uuid');
      });

      test('retries a refused recipient only once', () async {
        await setUpService();
        backend.answer('POST', '/subscriptions/register/', () => recipientNotFound);
        var reregisterCalls = 0;

        await expectLater(
          service.createUpdateSubscription(
            recipientId: 'deleted-recipient',
            reregisterRecipient: () async {
              reregisterCalls++;
              return 'new-recipient';
            },
          ),
          throwsA(isA<NotificationBackendException>()),
        );
        expect(backend.requestsTo('POST', '/subscriptions/register/'), hasLength(2));
        expect(reregisterCalls, 1);
      });

      test('does not retry when the application id is unknown', () async {
        await setUpService();
        backend.answer('POST', '/subscriptions/register/', () => FakeBackend.json(400, {
              'application_id': ['Invalid pk "app-id" - object does not exist.'],
              'recipient_id': ['Recipient not found.'],
            }));

        await expectLater(
          service.createUpdateSubscription(
            recipientId: 'recipient',
            reregisterRecipient: () async => fail('must not re-register the recipient'),
          ),
          throwsA(isA<NotificationBackendException>()
              .having((exception) => exception.isInvalidApplication, 'isInvalidApplication', isTrue)),
        );
        expect(backend.requestsTo('POST', '/subscriptions/register/'), hasLength(1));
      });

      test('throws a refused recipient without a way to re-register it', () async {
        await setUpService();
        backend.answer('POST', '/subscriptions/register/', () => recipientNotFound);

        await expectLater(
          service.createUpdateSubscription(recipientId: 'deleted-recipient'),
          throwsA(isA<NotificationBackendException>()
              .having((exception) => exception.hasErrorFor('recipient_id'), 'hasErrorFor', isTrue)),
        );
      });

      test('stores nothing when registering fails', () async {
        await setUpService();
        backend.answer('POST', '/subscriptions/register/', () => FakeBackend.html(502));

        await expectLater(
          service.createUpdateSubscription(recipientId: 'recipient', token: 'device-token'),
          throwsA(isA<NotificationBackendException>()),
        );
        expect(await service.getSubscriptionId(), isNull);
        expect(await service.getLastSeenToken(), isNull);
      });
    });

    group('createSubscription', () {
      test('throws and stores nothing when the backend returns no uuid', () async {
        await setUpService();
        backend.answer('POST', '/subscriptions/register/', () => FakeBackend.json(201, {}));

        final payload = service.getRegisterPayload(recipientId: 'recipient', token: 'device-token');
        await expectLater(service.createSubscription(payload: payload), throwsA(isA<NotificationBackendException>()));
        expect(await service.getSubscriptionId(), isNull);
        expect(await service.getLastSeenToken(), isNull);
      });
    });
  });
}
