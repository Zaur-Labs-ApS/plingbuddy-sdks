import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/languages.dart';
import 'package:notification_backend/notification_backend.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/notification_backend_method_channel.dart';
import 'package:notification_backend/recipients.dart';
import 'package:notification_backend/token_store.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'helpers/fake_backend.dart';

const applicationId = 'app-id';
const baseUrl = 'https://notifications.example.com';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final NotificationBackendPlatform initialPlatform = NotificationBackendPlatform.instance;

  late FakeBackend backend;
  late FakeNotificationBackendPlatform platform;
  late NotificationBackend notificationBackend;

  setUp(() {
    backend = FakeBackend();
    platform = FakeNotificationBackendPlatform();
    NotificationBackendPlatform.instance = platform;
    notificationBackend = NotificationBackend();
    PackageInfo.setMockInitialValues(
      appName: 'Example',
      packageName: 'dk.zaur.example',
      version: '1.2.3',
      buildNumber: '45',
      buildSignature: '',
    );
  });

  tearDown(() => notificationBackend.dispose());

  Future<void> init({
    Map<String, String> storedTokens = const {},
    String? externalId,
    RecipientData? recipientData,
  }) {
    useInMemoryPreferences(storedTokens);
    return backend.run(() => notificationBackend.init(
          applicationId: applicationId,
          baseUrl: baseUrl,
          externalId: externalId,
          recipientData: recipientData,
        ));
  }

  const returningUser = {
    recipientSPKey: 'existing-recipient',
    subscriptionSPKey: 'existing-subscription',
    lastSeenDeviceTokenSPKey: 'device-token',
  };

  test('$MethodChannelNotificationBackend is the default instance', () {
    expect(initialPlatform, isInstanceOf<MethodChannelNotificationBackend>());
  });

  group('init', () {
    test('registers a new recipient on first launch', () async {
      await init(externalId: 'user-1', recipientData: RecipientData(email: 'jane@example.com'));

      final register = backend.requestsTo('POST', '/recipients/register/');
      expect(register, hasLength(1));
      expect(register.single.url.host, 'notifications.example.com');
      expect(register.single.body, {
        'application_id': applicationId,
        'external_id': 'user-1',
        'email': 'jane@example.com',
      });
      expect(await notificationBackend.recipients.getRecipientId(), 'recipient-uuid');
    });

    test('does not create a subscription before permission is asked', () async {
      platform.token = 'device-token';

      await init();

      expect(backend.requestsTo('POST', '/subscriptions/register/'), isEmpty);
      expect(platform.getTokenCalls, 0);
    });

    test('updates the stored recipient on later launches', () async {
      await init(storedTokens: {recipientSPKey: 'existing-recipient'}, externalId: 'user-1');

      final update = backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/');
      expect(update, hasLength(1));
      expect(update.single.body['external_id'], 'user-1');
      expect(backend.requestsTo('POST', ''), isEmpty);
    });

    test('updates the subscription when the device token changed', () async {
      platform.token = 'rotated-token';

      await init(storedTokens: returningUser);

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update, hasLength(1));
      expect(update.single.body['provider_token'], 'rotated-token');
    });

    test(
      'leaves the subscription alone when the device token is unchanged',
      () async {
        platform.token = 'device-token';

        await init(storedTokens: returningUser);

        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), isEmpty);
      },
    );

    test('throws when the backend refuses the recipient', () async {
      backend.answer('POST', '/recipients/register/', () => FakeBackend.json(400, {'country': ['"XX" is not a valid choice.']}));

      await expectLater(
        init(recipientData: RecipientData(countryCode: 'XX')),
        throwsA(isA<NotificationBackendException>().having((exception) => exception.statusCode, 'statusCode', 400)),
      );
    });

    test('refuses unsupported platforms before calling native code or the backend', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      await expectLater(init(), throwsUnsupportedError);
      expect(platform.getOperatingSystemVersionCalls, 0);
      expect(backend.requests, isEmpty);
    });

    test('registers the recipient and subscription again when the backend lost them', () async {
      platform.token = 'device-token';
      backend.answer('PUT', '/recipients/existing-recipient/update_info/', () => FakeBackend.json(404, {}));

      await init(storedTokens: returningUser, externalId: 'user-1');

      expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-1');
      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'recipient-uuid');
      expect(register.single.body['provider_token'], 'device-token');
      expect(backend.requestsTo('PUT', '/subscriptions/'), isEmpty);
      expect(await notificationBackend.subscriptions.getSubscriptionId(), 'subscription-uuid');
    });

    test('starts over when the stored ids belong to another application', () async {
      await init(storedTokens: {...returningUser, scopeSPKey: 'other-app@notifications.example.com'});

      expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(1));
      expect(backend.requestsTo('PUT', ''), isEmpty);
      expect(await notificationBackend.subscriptions.getSubscriptionId(), isNull);
    });

    test('forwards the language code', () async {
      await init(recipientData: RecipientData(language: Languages.da));

      expect(backend.requestsTo('POST', '/recipients/register/').single.body['language'], 'da');
    });
  });

  group('askForPermission', () {
    test('subscribes with the token when permission is granted', () async {
      await init();
      platform.permissionToken = 'device-token';

      expect(await notificationBackend.askForPermission(), isTrue);

      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register, hasLength(1));
      expect(register.single.body['recipient_id'], 'recipient-uuid');
      expect(register.single.body['provider_token'], 'device-token');
      expect(register.single.body['is_subscribed'], isTrue);
      expect(register.single.body['app_version'], '1.2.3');
      expect(await notificationBackend.subscriptions.getSubscriptionId(), 'subscription-uuid');
    });

    test('sends the native OS version, fetched once', () async {
      platform.operatingSystemVersion = '14';
      await init();
      platform.permissionToken = 'device-token';

      await notificationBackend.askForPermission();
      await notificationBackend.askForPermission();

      final requests = [
        ...backend.requestsTo('POST', '/subscriptions/register/'),
        ...backend.requestsTo('PUT', '/subscriptions/subscription-uuid/update_info/'),
      ];
      expect(requests, hasLength(2));
      expect(requests.map((request) => request.body['operating_system_version']), everyElement('14'));
      expect(platform.getOperatingSystemVersionCalls, 1);
    });

    test('sends an empty OS version when the platform reports none', () async {
      platform.operatingSystemVersion = null;
      await init();
      platform.permissionToken = 'device-token';

      await notificationBackend.askForPermission();

      expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['operating_system_version'], '');
    });

    test('records an unsubscribed device when permission is denied', () async {
      await init();
      platform.permissionToken = null;

      expect(await notificationBackend.askForPermission(), isFalse);

      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['provider_token'], isNull);
      expect(register.single.body['is_subscribed'], isFalse);
    });

    test('updates the existing subscription', () async {
      await init(storedTokens: {recipientSPKey: 'existing-recipient', subscriptionSPKey: 'existing-subscription'});
      platform.permissionToken = 'device-token';
      backend.requests.clear();

      expect(await notificationBackend.askForPermission(), isTrue);

      expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(1));
      expect(backend.requestsTo('POST', ''), isEmpty);
    });

    test('throws instead of reporting success when the backend refuses the subscription', () async {
      await init();
      platform.permissionToken = 'device-token';
      backend.answer('POST', '/subscriptions/register/', () => FakeBackend.json(500, {'detail': 'Server error'}));

      await expectLater(notificationBackend.askForPermission(), throwsA(isA<NotificationBackendException>()));
      expect(await notificationBackend.subscriptions.getSubscriptionId(), isNull);
    });

    test('registers the recipient again when the backend no longer knows it', () async {
      await init(externalId: 'user-1');
      platform.permissionToken = 'device-token';
      backend.answer('POST', '/subscriptions/register/',
          () => FakeBackend.json(400, {'recipient_id': ['Recipient not found.']}), times: 1);
      backend.recipientUuid = 'new-recipient';

      expect(await notificationBackend.askForPermission(), isTrue);

      final recipientRegister = backend.requestsTo('POST', '/recipients/register/');
      expect(recipientRegister.last.body['external_id'], 'user-1');
      expect(backend.requestsTo('POST', '/subscriptions/register/').last.body['recipient_id'], 'new-recipient');
      expect(await notificationBackend.recipients.getRecipientId(), 'new-recipient');
    });

    test('returns false without a recipient', () async {
      backend.answer('POST', '/recipients/register/', FakeBackend.networkError);
      await expectLater(init(), throwsA(isA<NotificationBackendException>()));
      platform.permissionToken = 'device-token';

      expect(await notificationBackend.askForPermission(), isFalse);
      expect(backend.requestsTo('POST', '/subscriptions/register/'), isEmpty);
    });
  });

  group('getToken', () {
    test('returns the platform token', () async {
      await init();
      platform.token = 'device-token';

      expect(await notificationBackend.getToken(), 'device-token');
    });

    test('returns null when not authorized', () async {
      await init();

      expect(await notificationBackend.getToken(), isNull);
    });
  });

  group('app resume', () {
    Future<void> resumeApp() async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
    }

    setUp(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));

    test('syncs a rotated token', () async {
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      backend.requests.clear();

      platform.token = 'rotated-token';
      await resumeApp();

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update, hasLength(1));
      expect(update.single.body['provider_token'], 'rotated-token');
    });

    test('marks the device unsubscribed when notifications were turned off', () async {
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      backend.requests.clear();

      platform.token = null;
      await resumeApp();

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update.single.body['is_subscribed'], isFalse);
    });

    test('does nothing before the user has a subscription', () async {
      await init();
      backend.requests.clear();

      platform.token = 'device-token';
      await resumeApp();

      expect(backend.requests, isEmpty);
    });
  });
}
