import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:notification_backend/notification_backend.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/notification_backend_method_channel.dart';
import 'package:notification_backend/src/device_events.dart';
import 'package:notification_backend/src/state_store.dart';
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
    // Each test is a fresh launch.
    DeviceEventRecorder.resetVisit();
    backend = FakeBackend();
    platform = FakeNotificationBackendPlatform();
    NotificationBackendPlatform.instance = platform;
    notificationBackend = NotificationBackend(retryDelays: instantRetryDelays);
    PackageInfo.setMockInitialValues(
      appName: 'Example',
      packageName: 'dk.zaur.example',
      version: '1.2.3',
      buildNumber: '45',
      buildSignature: '',
    );
  });

  tearDown(() => notificationBackend.dispose());

  /// Runs [call], which must not throw, and checks that the SDK reported an
  /// error matching [exception] to [FlutterError.onError] meanwhile.
  Future<void> expectReported(Future<Object?> Function() call, Matcher exception) async {
    final reported = <FlutterErrorDetails>[];
    final originalOnError = FlutterError.onError;
    FlutterError.onError = reported.add;
    try {
      await call();
    } finally {
      FlutterError.onError = originalOnError;
    }
    expect(reported.map((details) => details.exception), contains(exception));
    expect(reported.map((details) => details.library), everyElement('notification_backend'));
  }

  /// Launches the app on [storedTokens] and waits for the events it sends in
  /// the background (at least `app_opened`), so they don't land in a test's
  /// later requests.
  Future<void> init({
    Map<String, String> storedTokens = const {},
    String? externalId,
    RecipientData? recipientData,
    bool fetchUserLocaleAndTimezone = false,
  }) async {
    useInMemoryPreferences(storedTokens);
    try {
      await backend.run(() => notificationBackend.init(
            applicationId: applicationId,
            baseUrl: baseUrl,
            externalId: externalId,
            recipientData: recipientData,
            fetchUserLocaleAndTimezone: fetchUserLocaleAndTimezone,
          ));
    } finally {
      await pumpEventQueue();
    }
  }

  const returningUser = {
    recipientSPKey: 'existing-recipient',
    subscriptionSPKey: 'existing-subscription',
    lastSeenDeviceTokenSPKey: 'device-token',
  };

  /// Starts the app again on the stored preferences, optionally as a new
  /// [version], in a new process, and waits like [init].
  Future<void> relaunch({String? externalId, String version = '1.2.3'}) async {
    DeviceEventRecorder.resetVisit();
    notificationBackend.dispose();
    notificationBackend = NotificationBackend(retryDelays: instantRetryDelays);
    PackageInfo.setMockInitialValues(
      appName: 'Example',
      packageName: 'dk.zaur.example',
      version: version,
      buildNumber: '45',
      buildSignature: '',
    );
    await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, externalId: externalId));
    await pumpEventQueue();
  }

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
      expect(await storedValue(recipientSPKey), 'recipient-uuid');
    });

    test('does not create a subscription without permission', () async {
      await init();

      expect(backend.requestsTo('POST', '/subscriptions/register/'), isEmpty);
    });

    test('registers the device when notifications are already enabled', () async {
      // Android below 13 enables notifications without asking.
      platform.token = 'device-token';

      await init();

      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'recipient-uuid');
      expect(register.single.body['provider_token'], 'device-token');
    });

    test('can be retried after it failed', () async {
      backend.answer('POST', '/recipients/register/', FakeBackend.networkError, times: 1);
      await expectReported(() => init(), isA<NotificationBackendException>());

      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));

      expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(2));
      expect(await storedValue(recipientSPKey), 'recipient-uuid');
    });

    test('does not repeat an anonymous registration right after a network error', () async {
      backend.answer('POST', '/recipients/register/', FakeBackend.networkError, times: 1);

      await expectReported(() => init(), isA<NotificationBackendException>());

      expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(1));
    });

    test('repeats a registration with an external id after a network error', () async {
      backend.answer('POST', '/recipients/register/', FakeBackend.networkError, times: 1);

      await init(externalId: 'user-1');

      expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(2));
      expect(await storedValue(recipientSPKey), 'recipient-uuid');
    });

    test('creates one HTTP client and closes it on dispose', () async {
      final createdClients = <_ClosingClient>[];
      useInMemoryPreferences();

      await http.runWithClient(() async {
        await notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl);
        await notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, externalId: 'user-1');
      }, () {
        final client = _ClosingClient(backend.client);
        createdClients.add(client);
        return client;
      });
      expect(createdClients, hasLength(1));

      notificationBackend.dispose();
      expect(createdClients.single.closed, isTrue);
    });

    test('uses but does not close an injected HTTP client', () async {
      final injected = _ClosingClient(backend.client);
      notificationBackend = NotificationBackend(httpClient: injected, retryDelays: instantRetryDelays);
      useInMemoryPreferences();

      await notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl);
      notificationBackend.dispose();

      expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(1));
      expect(injected.closed, isFalse);
    });

    test('can be called again to send changed recipient data', () async {
      await init();

      await backend.run(() => notificationBackend.init(
            applicationId: applicationId,
            baseUrl: baseUrl,
            recipientData: RecipientData(email: 'jane@example.com'),
          ));

      final update = backend.requestsTo('PUT', '/recipients/recipient-uuid/update_info/');
      expect(update.single.body['email'], 'jane@example.com');
    });

    test('updates the stored recipient on later launches', () async {
      await init(
        storedTokens: {recipientSPKey: 'existing-recipient', recipientExternalIdSPKey: 'user-1'},
        externalId: 'user-1',
      );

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

    // The backend's last_seen_at only moves on a subscription write.
    test('checks in on every launch, even when nothing changed', () async {
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      backend.requests.clear();

      await relaunch();

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update, hasLength(1));
      expect(update.single.body['provider_token'], 'device-token');
      expect(update.single.body['is_subscribed'], isTrue);
      expect(update.single.body['app_version'], '1.2.3');
      expect(backend.requestsTo('POST', '/subscriptions/register/'), isEmpty);
    });

    test('checks in an unsubscribed device too', () async {
      await init(storedTokens: {recipientSPKey: 'existing-recipient', subscriptionSPKey: 'existing-subscription'});
      backend.requests.clear();

      await relaunch();

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update, hasLength(1));
      expect(update.single.body['provider_token'], isNull);
      expect(update.single.body['is_subscribed'], isFalse);
    });

    test('registers the device again when the check-in finds it gone', () async {
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      backend.requests.clear();
      backend.answer('PUT', '/subscriptions/existing-subscription/update_info/', () => FakeBackend.json(404, {}));

      await relaunch();

      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'existing-recipient');
      expect(register.single.body['provider_token'], 'device-token');
      expect(await storedValue(subscriptionSPKey), 'subscription-uuid');
    });

    test('updates the subscription when the app version changed', () async {
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      backend.requests.clear();

      await relaunch(version: '2.0.0');

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update.single.body['app_version'], '2.0.0');
      expect(update.single.body['provider_token'], 'device-token');
    });

    test('reports it when the backend refuses the recipient', () async {
      backend.answer('POST', '/recipients/register/', () => FakeBackend.json(400, {'country': ['"XX" is not a valid choice.']}));

      await expectReported(
        () => init(recipientData: RecipientData(countryCode: 'XX')),
        isA<NotificationBackendException>().having((exception) => exception.statusCode, 'statusCode', 400),
      );
    });

    test('reports unsupported platforms before calling native code or the backend', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      await expectReported(() => init(), isUnsupportedError);
      expect(platform.getOperatingSystemVersionCalls, 0);
      expect(backend.requests, isEmpty);
    });

    test('registers the recipient and subscription again when the backend lost them', () async {
      platform.token = 'device-token';
      backend.answer('PUT', '/recipients/existing-recipient/update_info/', () => FakeBackend.json(404, {}));

      await init(storedTokens: {...returningUser, recipientExternalIdSPKey: 'user-1'}, externalId: 'user-1');

      expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-1');
      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'recipient-uuid');
      expect(register.single.body['provider_token'], 'device-token');
      expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), isEmpty);
      expect(await storedValue(subscriptionSPKey), 'subscription-uuid');
    });

    test('starts over when the stored ids belong to another application', () async {
      await init(storedTokens: {...returningUser, scopeSPKey: 'other-app@notifications.example.com'});

      expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(1));
      expect(backend.requestsTo('PUT', ''), isEmpty);
      expect(await storedValue(subscriptionSPKey), isNull);
    });

    for (final prefixedUrl in ['https://example.com/push', 'https://example.com/push/']) {
      test('keeps the path prefix of $prefixedUrl', () async {
        platform.token = 'device-token';
        useInMemoryPreferences();

        await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: prefixedUrl));

        expect(backend.requests.map((request) => request.path), [
          '/push/sdk/v1/subscriptions/recipients/register/',
          '/push/sdk/v1/subscriptions/register/',
        ]);
      });
    }

    test('forwards the language as given', () async {
      await init(recipientData: RecipientData(language: 'pt-BR'));

      expect(backend.requestsTo('POST', '/recipients/register/').single.body['language'], 'pt-BR');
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
      expect(await storedValue(subscriptionSPKey), 'subscription-uuid');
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

    test('reports it when the backend refuses the subscription, and still answers whether permission was granted',
        () async {
      await init();
      platform.permissionToken = 'device-token';
      backend.answer('POST', '/subscriptions/register/', () => FakeBackend.json(500, {'detail': 'Server error'}));

      late bool granted;
      await expectReported(
        () async => granted = await notificationBackend.askForPermission(),
        isA<NotificationBackendException>(),
      );
      expect(granted, isTrue);
      expect(await storedValue(subscriptionSPKey), isNull);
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
      expect(await storedValue(recipientSPKey), 'new-recipient');
    });

    test('registers the recipient first when init could not', () async {
      backend.answer('POST', '/recipients/register/', () => FakeBackend.json(500, {}), times: 1);
      await expectReported(() => init(externalId: 'user-1'), isA<NotificationBackendException>());
      platform.permissionToken = 'device-token';

      expect(await notificationBackend.askForPermission(), isTrue);

      expect(backend.requestsTo('POST', '/recipients/register/').last.body['external_id'], 'user-1');
      expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'recipient-uuid');
    });

    test('passes the settings dialog texts to the native side', () async {
      await init();

      await notificationBackend.askForPermission(
        settingsTitle: 'Notifikationer er slået fra',
        settingsMessage: 'Åbn indstillinger',
        settingsOpenButton: 'Åbn',
        settingsCancelButton: 'Ikke nu',
      );

      expect(platform.lastSettingsTexts, {
        'settingsTitle': 'Notifikationer er slået fra',
        'settingsMessage': 'Åbn indstillinger',
        'settingsOpenButton': 'Åbn',
        'settingsCancelButton': 'Ikke nu',
      });
    });

    test('reports being called before init, and answers false without asking', () async {
      late bool granted;
      await expectReported(() async => granted = await notificationBackend.askForPermission(), isStateError);
      expect(granted, isFalse);
      expect(platform.askForPermissionCalls, 0);
    });

    test('waits for a running init', () async {
      platform.permissionToken = 'device-token';
      useInMemoryPreferences();

      await backend.run(() async {
        final initializing = notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl);
        final subscribed = notificationBackend.askForPermission();
        await initializing;
        expect(await subscribed, isTrue);
      });

      expect(backend.requests.map((request) => request.path).first, endsWith('/recipients/register/'));
      expect(backend.requestsTo('POST', '/subscriptions/register/'), hasLength(1));
    });

    test('registers one subscription when called twice at once', () async {
      await init();
      platform.permissionToken = 'device-token';

      await Future.wait([notificationBackend.askForPermission(), notificationBackend.askForPermission()]);

      expect(backend.requestsTo('POST', '/subscriptions/register/'), hasLength(1));
      expect(backend.requestsTo('PUT', '/subscriptions/subscription-uuid/update_info/'), hasLength(1));
    });
  });

  group('APNs environment', () {
    void runOnIOS() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
    }

    for (final externalId in [null, 'user-1']) {
      test('is sent as the environment on iOS (external id: $externalId)', () async {
        runOnIOS();
        await init(externalId: externalId);
        platform.permissionToken = 'device-token';

        await notificationBackend.askForPermission();

        final register = backend.requestsTo('POST', '/subscriptions/register/').single;
        expect(register.body['provider'], 'apple');
        expect(register.body['environment'], 'sandbox');
        expect(register.body, isNot(contains('provider_data')));
      });
    }

    test('is production when the native side reports none', () async {
      runOnIOS();
      platform.apnsEnvironment = null;
      await init();
      platform.permissionToken = 'device-token';

      await notificationBackend.askForPermission();

      expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['environment'], 'production');
    });

    test('is not asked for or sent on Android', () async {
      await init();
      platform.permissionToken = 'device-token';

      await notificationBackend.askForPermission();

      expect(platform.getApnsEnvironmentCalls, 0);
      final register = backend.requestsTo('POST', '/subscriptions/register/').single;
      expect(register.body, isNot(contains('environment')));
      expect(register.body, isNot(contains('provider_data')));
    });

    test('is fetched once per instance', () async {
      runOnIOS();
      await init();
      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));

      expect(platform.getApnsEnvironmentCalls, 1);
    });

    test('is sent again when it changes, even with the same token', () async {
      runOnIOS();
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/').last.body['environment'], 'sandbox');

      // E.g. the same device moved from a development build to a TestFlight build.
      platform.apnsEnvironment = 'production';
      await relaunch();

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update.last.body['environment'], 'production');
    });

    test('is sent to a device last synced as provider data', () async {
      runOnIOS();
      platform.token = 'device-token';
      // What an SDK version that sent the environment in provider_data stored.
      await init(storedTokens: {
        ...returningUser,
        lastSentDeviceSPKey: '{"is_subscribed":true,"app_version":"1.2.3","operating_system":"ios",'
            '"operating_system_version":"17.5","provider_data":{"apns_environment":"development"}}',
      });

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update, hasLength(1));
      expect(update.single.body['environment'], 'sandbox');
      expect(update.single.body, isNot(contains('provider_data')));
    });
  });

  group('subscription data', () {
    final pixel = SubscriptionData(deviceProperties: {'model': 'Pixel 9'});

    Future<void> initWith(SubscriptionData? subscriptionData, {String? externalId}) =>
        backend.run(() => notificationBackend.init(
              applicationId: applicationId,
              baseUrl: baseUrl,
              externalId: externalId,
              subscriptionData: subscriptionData,
            ));

    for (final externalId in [null, 'user-1']) {
      test('is sent when permission is granted (external id: $externalId)', () async {
        useInMemoryPreferences();
        await initWith(pixel, externalId: externalId);
        platform.permissionToken = 'device-token';

        await notificationBackend.askForPermission();

        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['device_properties'], {'model': 'Pixel 9'});
      });
    }

    test('is kept for the syncs on resume', () async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      platform.token = 'device-token';
      useInMemoryPreferences(returningUser);
      await initWith(pixel);
      backend.requests.clear();

      platform.token = 'rotated-token';
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update.single.body['device_properties'], {'model': 'Pixel 9'});
    });

    test('is sent again when it changes, even with the same token', () async {
      platform.token = 'device-token';
      useInMemoryPreferences(returningUser);
      await initWith(pixel);
      expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/').last.body['device_properties'], {'model': 'Pixel 9'});

      await initWith(SubscriptionData(deviceProperties: {'model': 'Pixel 10'}));

      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update.last.body['device_properties'], {'model': 'Pixel 10'});
    });

    test('moves with the device to a new user', () async {
      platform.token = 'device-token';
      useInMemoryPreferences({...returningUser, recipientExternalIdSPKey: 'user-1'});

      await initWith(pixel, externalId: 'user-2');

      expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['device_properties'], {'model': 'Pixel 9'});
    });
  });

  group('device locale and time zone', () {
    const signedInUser = {...returningUser, recipientExternalIdSPKey: 'user-1'};

    Map<String, Object?> localeFields(Map<dynamic, dynamic> body) => {
          for (final field in ['country', 'language', 'timezone'])
            if (body.containsKey(field)) field: body[field],
        };

    const deviceFields = {'country': 'DK', 'language': 'da-DK', 'timezone': 'Europe/Copenhagen'};

    test('are not read or sent by default', () async {
      await init();

      expect(platform.getLocaleAndTimezoneCalls, 0);
      expect(localeFields(backend.requestsTo('POST', '/recipients/register/').single.body), isEmpty);
    });

    test('are sent with the recipient when asked for', () async {
      await init(fetchUserLocaleAndTimezone: true);

      final register = backend.requestsTo('POST', '/recipients/register/').single.body;
      expect(localeFields(register), deviceFields);
    });

    test('fill in only what the recipient data leaves null', () async {
      await init(
        storedTokens: returningUser,
        recipientData: RecipientData(email: 'jane@example.com', language: 'en'),
        fetchUserLocaleAndTimezone: true,
      );

      final update = backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/').single.body;
      expect(update['email'], 'jane@example.com');
      expect(localeFields(update), {'country': 'DK', 'language': 'en', 'timezone': 'Europe/Copenhagen'});
    });

    test('leave out a region that is not a country', () async {
      platform.localeAndTimezone = const LocaleAndTimezone(language: 'es-419', country: '419', timezone: 'America/Mexico_City');

      await init(fetchUserLocaleAndTimezone: true);

      final register = backend.requestsTo('POST', '/recipients/register/').single.body;
      expect(localeFields(register), {'language': 'es-419', 'timezone': 'America/Mexico_City'});
    });

    test('are read again on every init', () async {
      await init(storedTokens: returningUser, fetchUserLocaleAndTimezone: true);
      platform.localeAndTimezone = const LocaleAndTimezone(language: 'en-US', country: 'US', timezone: 'America/New_York');

      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, fetchUserLocaleAndTimezone: true));

      final updates = backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/');
      expect(localeFields(updates.last.body), {'country': 'US', 'language': 'en-US', 'timezone': 'America/New_York'});
      expect(platform.getLocaleAndTimezoneCalls, 2);
    });

    test('are no longer sent once an init stops asking for them', () async {
      await init(storedTokens: returningUser, fetchUserLocaleAndTimezone: true);

      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));

      final updates = backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/');
      expect(localeFields(updates.last.body), isEmpty);
    });

    test('are reported and left out when reading them fails, without failing init', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.localeAndTimezoneError = PlatformException(code: 'failed');

      await init(recipientData: RecipientData(email: 'jane@example.com'), fetchUserLocaleAndTimezone: true);

      final register = backend.requestsTo('POST', '/recipients/register/').single.body;
      expect(register['email'], 'jane@example.com');
      expect(localeFields(register), isEmpty);
      expect(reported.single.exception, isA<PlatformException>());
      expect(reported.single.library, 'notification_backend');
    });

    test('are sent when signing in claims the anonymous recipient', () async {
      await init(storedTokens: returningUser, externalId: 'user-1', fetchUserLocaleAndTimezone: true);

      final claim = backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/').single.body;
      expect(claim['external_id'], 'user-1');
      expect(localeFields(claim), deviceFields);
    });

    test("are sent with the new user's recipient when the device moves", () async {
      platform.token = 'device-token';
      backend.recipientUuid = 'user-2-recipient';
      backend.registerStatus = 200;

      await init(storedTokens: signedInUser, externalId: 'user-2', fetchUserLocaleAndTimezone: true);

      final register = backend.requestsTo('POST', '/recipients/register/').single.body;
      expect(register['external_id'], 'user-2');
      expect(localeFields(register), deviceFields);
    });

    test('are sent with the anonymous recipient a logout moves the device to', () async {
      platform.token = 'device-token';
      await init(
        storedTokens: signedInUser,
        recipientData: RecipientData(email: 'jane@example.com', language: 'en'),
        fetchUserLocaleAndTimezone: true,
      );
      backend.requests.clear();
      backend.recipientUuid = 'anonymous-recipient';
      backend.registerStatus = 200;

      await notificationBackend.logout();

      // The device's own values, not the signed-out user's email or chosen language.
      expect(backend.requestsTo('POST', '/recipients/register/').single.body, {'application_id': applicationId, ...deviceFields});
    });

    test('are sent with the anonymous recipient when a failed logout is finished later', () async {
      platform.token = 'device-token';
      await init(storedTokens: signedInUser, externalId: 'user-1', fetchUserLocaleAndTimezone: true);
      backend.answer('POST', '/recipients/register/', FakeBackend.networkError);
      await expectReported(() => notificationBackend.logout(), isA<NotificationBackendException>());
      backend.answer('POST', '/recipients/register/', () => FakeBackend.json(201, {'uuid': 'anonymous-recipient'}));
      backend.registerStatus = 200;
      backend.requests.clear();
      platform.permissionToken = 'device-token';

      await notificationBackend.askForPermission();

      expect(backend.requestsTo('POST', '/recipients/register/').single.body, {'application_id': applicationId, ...deviceFields});
      expect(await storedValue(recipientSPKey), 'anonymous-recipient');
    });

    test('keep the queue order of an init followed by a logout', () async {
      platform.token = 'device-token';
      useInMemoryPreferences(returningUser);
      backend.recipientUuid = 'anonymous-recipient';

      // Neither is awaited: the logout is asked for while init still runs.
      final initializing = backend.run(() => notificationBackend.init(
            applicationId: applicationId,
            baseUrl: baseUrl,
            externalId: 'user-1',
            fetchUserLocaleAndTimezone: true,
          ));
      final loggingOut = notificationBackend.logout();
      await initializing;
      await loggingOut;

      expect(backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/').single.body['external_id'], 'user-1');
      expect(await storedValue(recipientSPKey), 'anonymous-recipient');
      expect(await storedValue(recipientExternalIdSPKey), isNull);
    });
  });

  group('switching users', () {
    const signedInUser = {...returningUser, recipientExternalIdSPKey: 'user-1'};

    http.Response externalIdInUse() => FakeBackend.json(400, {
          'error': 'The supplied external_id does already exist on the application.',
          'error_code': 'does_already_exist',
        });

    group('signing in on an anonymous recipient', () {
      Future<void> signIn() => init(
            storedTokens: returningUser,
            externalId: 'user-1',
            recipientData: RecipientData(email: 'jane@example.com'),
          );

      test('gives the recipient the external id and keeps the device on it', () async {
        platform.token = 'device-token';

        await signIn();

        final claim = backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/');
        expect(claim.single.body['external_id'], 'user-1');
        expect(claim.single.body['email'], 'jane@example.com');
        expect(backend.requestsTo('POST', '/register/'), isEmpty);
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(1));
        expect(await storedValue(recipientSPKey), 'existing-recipient');
        expect(await storedValue(recipientExternalIdSPKey), 'user-1');
        expect(await storedValue(subscriptionSPKey), 'existing-subscription');
      });

      test('later inits with the same external id just update the recipient', () async {
        await signIn();
        backend.requests.clear();

        await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, externalId: 'user-1'));

        expect(backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/').single.body['external_id'], 'user-1');
        expect(backend.requestsTo('POST', ''), isEmpty);
      });

      test("moves the device to the user's recipient when another one already has the external id", () async {
        platform.token = 'device-token';
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', externalIdInUse);
        backend.recipientUuid = 'user-1-recipient';
        backend.subscriptionUuid = 'existing-subscription';
        backend.registerStatus = 200;

        await signIn();

        expect(backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/'), hasLength(1));
        expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-1');
        final register = backend.requestsTo('POST', '/subscriptions/register/');
        expect(register.single.body['recipient_id'], 'user-1-recipient');
        expect(register.single.body['provider_token'], 'device-token');
        expect(await storedValue(recipientSPKey), 'user-1-recipient');
        expect(await storedValue(recipientExternalIdSPKey), 'user-1');
      });

      test('askForPermission claims the recipient first after a failed claim', () async {
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', FakeBackend.networkError);
        await expectReported(() => signIn(), isA<NotificationBackendException>());
        expect(await storedValue(recipientExternalIdSPKey), isNull);
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', () => http.Response('', 204));
        backend.requests.clear();
        platform.permissionToken = 'device-token';

        expect(await notificationBackend.askForPermission(), isTrue);

        expect(backend.requests.first.path, endsWith('/recipients/existing-recipient/update_info/'));
        expect(backend.requests.first.body['external_id'], 'user-1');
        expect(backend.requestsTo('POST', '/recipients/register/'), isEmpty);
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(1));
        expect(await storedValue(recipientExternalIdSPKey), 'user-1');
      });
    });

    test('moves the device to the new user instead of renaming the recipient', () async {
      platform.token = 'device-token';
      backend.recipientUuid = 'user-2-recipient';
      backend.subscriptionUuid = 'existing-subscription';
      backend.registerStatus = 200;

      await init(storedTokens: signedInUser, externalId: 'user-2');

      expect(backend.requestsTo('PUT', '/update_info/'), isEmpty);
      expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-2');
      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'user-2-recipient');
      expect(register.single.body['provider_token'], 'device-token');
      expect(await storedValue(recipientExternalIdSPKey), 'user-2');
      expect(await storedValue(subscriptionSPKey), 'existing-subscription');
    });

    test('registers a fresh subscription for the new user without a token', () async {
      backend.recipientUuid = 'user-2-recipient';
      backend.subscriptionUuid = 'new-subscription';

      await init(storedTokens: signedInUser, externalId: 'user-2');

      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'user-2-recipient');
      expect(register.single.body['provider_token'], isNull);
      expect(await storedValue(subscriptionSPKey), 'new-subscription');
    });

    test('keeps the current user when init gets no external id', () async {
      platform.token = 'device-token';

      await init(storedTokens: signedInUser);

      final update = backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/');
      expect(update.single.body, isNot(contains('external_id')));
      expect(backend.requestsTo('POST', '/register/'), isEmpty);
      expect(await storedValue(recipientExternalIdSPKey), 'user-1');
    });

    test('keeps the stored ids when registering the new user fails', () async {
      backend.answer('POST', '/recipients/register/', FakeBackend.networkError);

      await expectReported(
        () => init(storedTokens: signedInUser, externalId: 'user-2'),
        isA<NotificationBackendException>(),
      );

      expect(await storedValue(recipientSPKey), 'existing-recipient');
      expect(await storedValue(recipientExternalIdSPKey), 'user-1');
      expect(await storedValue(subscriptionSPKey), 'existing-subscription');
    });

    void expectNothingSentFor(String recipientId) {
      expect(backend.requestsTo('PUT', '/recipients/$recipientId/update_info/'), isEmpty);
      expect(backend.requests.map((request) => request.body['recipient_id']), isNot(contains(recipientId)));
    }

    test('init applies its user in queue order, after a logout started before it', () async {
      platform.token = 'device-token';
      await init(storedTokens: signedInUser, externalId: 'user-1');
      backend.requests.clear();
      backend.answer('POST', '/recipients/register/', () => FakeBackend.json(201, {'uuid': 'anonymous-recipient'}), times: 1);
      backend.recipientUuid = 'user-2-recipient';

      final loggingOut = notificationBackend.logout();
      await backend.run(() => notificationBackend.init(
            applicationId: applicationId,
            baseUrl: baseUrl,
            externalId: 'user-2',
            recipientData: RecipientData(email: 'jane@example.com'),
            subscriptionData: SubscriptionData(deviceProperties: {'model': 'Pixel 10'}),
          ));
      await loggingOut;

      // The logout's anonymous recipient is then claimed by the user signing in.
      expect(backend.requestsTo('POST', '/recipients/register/').single.body, {'application_id': applicationId});
      final claim = backend.requestsTo('PUT', '/recipients/anonymous-recipient/update_info/');
      expect(claim.single.body['external_id'], 'user-2');
      expect(claim.single.body['email'], 'jane@example.com');
      expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'anonymous-recipient');
      expect(backend.requestsTo('PUT', '/subscriptions/subscription-uuid/update_info/').last.body['device_properties'], {'model': 'Pixel 10'});
      expect(await storedValue(recipientSPKey), 'anonymous-recipient');
      expect(await storedValue(recipientExternalIdSPKey), 'user-2');
    });

    test('init without an external id after a logout started before it stays anonymous', () async {
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      backend.requests.clear();
      backend.recipientUuid = 'anonymous-recipient';

      final loggingOut = notificationBackend.logout();
      await backend.run(() => notificationBackend.init(
            applicationId: applicationId,
            baseUrl: baseUrl,
            recipientData: RecipientData(email: 'jane@example.com'),
          ));
      await loggingOut;

      expect(backend.requestsTo('POST', '/recipients/register/').single.body, {'application_id': applicationId});
      expect(backend.requestsTo('PUT', '/recipients/anonymous-recipient/update_info/').single.body['email'], 'jane@example.com');
      expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'anonymous-recipient');
      expectNothingSentFor('existing-recipient');
      expect(await storedValue(recipientExternalIdSPKey), isNull);
    });

    group('after a failed switch', () {
      /// Lets init(externalId: 'user-2') fail on a device stored as [storedTokens],
      /// then makes the backend answer again for the user's recipient.
      Future<void> failSwitch() async {
        platform.token = 'device-token';
        backend.answer('POST', '/recipients/register/', FakeBackend.networkError);
        await expectReported(
          () => init(storedTokens: signedInUser, externalId: 'user-2'),
          isA<NotificationBackendException>(),
        );
        backend.answer('POST', '/recipients/register/', () => FakeBackend.json(200, {'uuid': 'user-2-recipient'}));
        backend.subscriptionUuid = 'existing-subscription';
        backend.registerStatus = 200;
        backend.requests.clear();
      }

      test('askForPermission moves the device first', () async {
        await failSwitch();
        platform.permissionToken = 'device-token';

        expect(await notificationBackend.askForPermission(), isTrue);

        expect(backend.requests.first.path, endsWith('/recipients/register/'));
        expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-2');
        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'user-2-recipient');
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(1));
        expectNothingSentFor('existing-recipient');
        expect(await storedValue(recipientSPKey), 'user-2-recipient');
        expect(await storedValue(recipientExternalIdSPKey), 'user-2');
      });

      test('askForPermission writes nothing when the move fails again', () async {
        await failSwitch();
        backend.answer('POST', '/recipients/register/', FakeBackend.networkError);
        platform.permissionToken = 'device-token';

        await expectReported(() => notificationBackend.askForPermission(), isA<NotificationBackendException>());

        expect(backend.requests.where((request) => !request.path.endsWith('/recipients/register/')), isEmpty);
        expect(await storedValue(recipientSPKey), 'existing-recipient');
        expect(await storedValue(subscriptionSPKey), 'existing-subscription');
      });

      test('init without an external id moves the device too', () async {
        await failSwitch();

        await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));

        expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-2');
        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'user-2-recipient');
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), isEmpty);
        expectNothingSentFor('existing-recipient');
      });

      test('a successful init finishes it, so later writes go straight to the user', () async {
        await failSwitch();
        await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, externalId: 'user-2'));
        backend.requests.clear();
        platform.permissionToken = 'device-token';

        await notificationBackend.askForPermission();

        expect(backend.requestsTo('POST', ''), isEmpty);
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(1));
      });

      test('logout drops it and moves the device from the stored recipient', () async {
        await failSwitch();
        backend.answer('POST', '/recipients/register/', () => FakeBackend.json(201, {'uuid': 'anonymous-recipient'}));

        await notificationBackend.logout();

        expect(backend.requestsTo('POST', '/recipients/register/').single.body, {'application_id': applicationId});
        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'anonymous-recipient');
        expect(await storedValue(recipientExternalIdSPKey), isNull);

        backend.requests.clear();
        platform.permissionToken = 'device-token';
        await notificationBackend.askForPermission();
        expect(backend.requestsTo('POST', '/recipients/register/'), isEmpty);
      });
    });

    test('logout moves the device to a new anonymous recipient', () async {
      platform.token = 'device-token';
      await init(storedTokens: signedInUser, externalId: 'user-1', recipientData: RecipientData(email: 'jane@example.com'));
      backend.requests.clear();
      backend.recipientUuid = 'anonymous-recipient';
      backend.registerStatus = 200;

      await notificationBackend.logout();

      expect(backend.requestsTo('POST', '/recipients/register/').single.body, {'application_id': applicationId});
      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'anonymous-recipient');
      expect(register.single.body['provider_token'], 'device-token');
      expect(await storedValue(recipientExternalIdSPKey), isNull);
    });

    test('a later init with an external id attaches the device to that user again', () async {
      platform.token = 'device-token';
      await init(storedTokens: signedInUser, externalId: 'user-1');
      await notificationBackend.logout();
      backend.requests.clear();
      backend.answer('PUT', '/recipients/recipient-uuid/update_info/', externalIdInUse);

      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, externalId: 'user-1'));

      expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-1');
      expect(backend.requestsTo('POST', '/subscriptions/register/'), hasLength(1));
    });

    group('after a failed logout', () {
      /// Signs in as [previousUser] (anonymous if null) on a device with a
      /// subscription and lets logout fail, then makes the backend answer again.
      Future<void> failLogout({String? previousUser = 'user-1'}) async {
        platform.token = 'device-token';
        await init(storedTokens: {...returningUser, recipientExternalIdSPKey: ?previousUser}, externalId: previousUser);
        backend.answer('POST', '/recipients/register/', FakeBackend.networkError);
        await expectReported(() => notificationBackend.logout(), isA<NotificationBackendException>());
        expect(await storedValue(pendingLogoutRecipientSPKey), 'existing-recipient');
        backend.answer('POST', '/recipients/register/', () => FakeBackend.json(201, {'uuid': 'anonymous-recipient'}));
        backend.subscriptionUuid = 'existing-subscription';
        backend.registerStatus = 200;
        backend.requests.clear();
      }

      void expectLoggedOut() {
        expect(backend.requestsTo('POST', '/recipients/register/').single.body, {'application_id': applicationId});
        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'anonymous-recipient');
        expectNothingSentFor('existing-recipient');
      }

      for (final previousUser in [null, 'user-1']) {
        test('askForPermission finishes it first (previous external id: $previousUser)', () async {
          await failLogout(previousUser: previousUser);
          platform.permissionToken = 'device-token';

          expect(await notificationBackend.askForPermission(), isTrue);

          expect(backend.requests.first.path, endsWith('/recipients/register/'));
          expectLoggedOut();
          expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(1));
          expect(await storedValue(pendingLogoutRecipientSPKey), isNull);
          expect(await storedValue(recipientSPKey), 'anonymous-recipient');
        });

        test('a plain init after a relaunch finishes it (previous external id: $previousUser)', () async {
          await failLogout(previousUser: previousUser);

          await relaunch();

          expectLoggedOut();
          expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), isEmpty);
          expect(await storedValue(pendingLogoutRecipientSPKey), isNull);
          expect(await storedValue(recipientExternalIdSPKey), isNull);
        });
      }

      test('askForPermission writes nothing when the logout fails again', () async {
        await failLogout();
        backend.answer('POST', '/recipients/register/', FakeBackend.networkError);
        platform.permissionToken = 'device-token';

        await expectReported(() => notificationBackend.askForPermission(), isA<NotificationBackendException>());

        expect(backend.requests.where((request) => !request.path.endsWith('/recipients/register/')), isEmpty);
        expect(await storedValue(pendingLogoutRecipientSPKey), 'existing-recipient');
        expect(await storedValue(recipientSPKey), 'existing-recipient');
      });

      test('registers no second anonymous recipient when only the subscription move failed', () async {
        platform.token = 'device-token';
        await init(storedTokens: signedInUser, externalId: 'user-1');
        backend.recipientUuid = 'anonymous-recipient';
        backend.answer('POST', '/subscriptions/register/', () => FakeBackend.json(500, {}), times: 1);
        await expectReported(() => notificationBackend.logout(), isA<NotificationBackendException>());
        backend.requests.clear();
        platform.permissionToken = 'device-token';

        await notificationBackend.askForPermission();

        expect(backend.requestsTo('POST', '/recipients/register/'), isEmpty);
        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'anonymous-recipient');
        expect(await storedValue(pendingLogoutRecipientSPKey), isNull);
      });

      test('init with another external id replaces it with a move to that user', () async {
        await failLogout();
        backend.answer('POST', '/recipients/register/', () => FakeBackend.json(200, {'uuid': 'user-2-recipient'}));

        await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, externalId: 'user-2'));

        expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-2');
        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'user-2-recipient');
        expect(await storedValue(pendingLogoutRecipientSPKey), isNull);
      });

      test('init with an external id moves the device instead of claiming the anonymous recipient it leaves', () async {
        await failLogout(previousUser: null);
        backend.answer('POST', '/recipients/register/', () => FakeBackend.json(200, {'uuid': 'user-2-recipient'}));

        await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, externalId: 'user-2'));

        expectNothingSentFor('existing-recipient');
        expect(backend.requestsTo('POST', '/recipients/register/').single.body['external_id'], 'user-2');
        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'user-2-recipient');
        expect(await storedValue(pendingLogoutRecipientSPKey), isNull);
      });

      test('init with the same external id keeps the device with that user', () async {
        await failLogout();

        await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl, externalId: 'user-1'));

        expect(backend.requestsTo('POST', ''), isEmpty);
        expect(backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/'), hasLength(1));
        expect(await storedValue(pendingLogoutRecipientSPKey), isNull);
      });
    });

    test('logout reports being called before init', () async {
      await expectReported(() => notificationBackend.logout(), isStateError);
    });
  });

  group('state shared with the native side', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    });

    tearDown(() => debugDefaultTargetPlatformOverride = null);

    Map<String, String?> sharedState(String? subscriptionId) =>
        {'applicationId': applicationId, 'baseUrl': '$baseUrl/', 'subscriptionId': subscriptionId};

    test('is shared without a subscription, then with the registered one', () async {
      await init();
      platform.permissionToken = 'device-token';

      await notificationBackend.askForPermission();

      expect(platform.sharedStates, [sharedState(null), sharedState('subscription-uuid')]);
    });

    test('is shared once while nothing changes', () async {
      platform.token = 'device-token';
      platform.permissionToken = 'device-token';
      await init(storedTokens: returningUser);

      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));
      await notificationBackend.askForPermission();

      expect(platform.sharedStates, [sharedState('existing-subscription')]);
    });

    test('is shared again on every launch, which catches up an extension added by an update', () async {
      await init(storedTokens: returningUser);

      await relaunch();

      expect(platform.sharedStates, [sharedState('existing-subscription'), sharedState('existing-subscription')]);
    });

    test("is the new user's subscription after a user switch", () async {
      platform.token = 'device-token';
      backend.subscriptionUuid = 'user-2-subscription';

      await init(storedTokens: {...returningUser, recipientExternalIdSPKey: 'user-1'}, externalId: 'user-2');

      expect(platform.sharedStates, [sharedState('existing-subscription'), sharedState('user-2-subscription')]);
    });

    test('is the anonymous subscription after a logout', () async {
      backend.subscriptionUuid = 'anonymous-subscription';
      await init(storedTokens: returningUser);

      await notificationBackend.logout();

      expect(platform.sharedStates.last, sharedState('anonymous-subscription'));
    });

    test("never shares another application's subscription", () async {
      await init(storedTokens: {...returningUser, scopeSPKey: 'other-app@notifications.example.com'});

      expect(platform.sharedStates, [sharedState(null)]);
    });

    test('is removed when a failed move left no subscription', () async {
      platform.token = 'device-token';
      backend.answer('POST', '/subscriptions/register/', FakeBackend.networkError);

      await expectReported(
        () => init(storedTokens: {...returningUser, recipientExternalIdSPKey: 'user-1'}, externalId: 'user-2'),
        isA<NotificationBackendException>(),
      );

      expect(await storedValue(subscriptionSPKey), isNull);
      expect(platform.sharedStates, [sharedState('existing-subscription'), sharedState(null)]);
    });

    test('is shared on Android too', () async {
      debugDefaultTargetPlatformOverride = null;
      await init();
      platform.permissionToken = 'device-token';

      await notificationBackend.askForPermission();

      expect(platform.sharedStates, [sharedState(null), sharedState('subscription-uuid')]);
    });

    test('failing to share is reported, not thrown, and retried after the next write', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.shareStateError = StateError('no App Group');

      await init(storedTokens: returningUser);

      // Once after the setup and once after the recipient write.
      expect(reported.map((details) => details.library), ['notification_backend', 'notification_backend']);
      expect(reported.map((details) => details.exception), everyElement(isA<StateError>()));
      expect(platform.sharedStates, isEmpty);

      platform.shareStateError = null;
      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));

      expect(platform.sharedStates, [sharedState('existing-subscription')]);
    });
  });

  group('queued events', () {
    // These are about sending; app_opened is covered under 'device events'.
    // Tests using fakeAsync create their instance inside it: one created
    // outside chains its writes on a future of the real zone, which fakeAsync
    // never runs.
    setUp(() => DeviceEventRecorder.resetVisit(alreadyOpened: true));

    Future<void> queue(String eventType, {String? stampedWith = 'existing-subscription'}) =>
        platform.queueEvent(endpoint: 'devices', subscriptionId: stampedWith, event: deviceEvent(eventType));

    List<Object?> sentEventTypes() => [
          for (final request in backend.eventRequests('devices'))
            [for (final event in request.body['events'] as List) (event as Map)['event_type']],
        ];

    test('are sent after init', () async {
      await queue('app_opened');

      await init(storedTokens: returningUser);
      await pumpEventQueue();

      expect(sentEventTypes(), [['app_opened']]);
      expect(backend.eventRequests('devices').single.body['subscription_id'], 'existing-subscription');
      expect(platform.queuedEvents, isEmpty);
    });

    test('wait until the device has a subscription, then go under it', () async {
      await queue('permission_granted', stampedWith: null);

      await init();
      await pumpEventQueue();

      expect(backend.eventRequests('devices'), isEmpty);
      expect(platform.queuedEvents, hasLength(1));

      platform.permissionToken = 'device-token';
      await notificationBackend.askForPermission();
      await pumpEventQueue();

      expect(backend.eventRequests('devices').single.body['subscription_id'], 'subscription-uuid');
      expect(platform.queuedEvents, isEmpty);
    });

    test('an earlier launch could not send are sent on the next', () async {
      backend.answer('POST', '/events/devices/', FakeBackend.networkError);
      await queue('app_opened');
      await init(storedTokens: returningUser);
      await pumpEventQueue();
      expect(platform.queuedEvents, hasLength(1));

      backend.answer('POST', '/events/devices/', () => http.Response('', 204));
      await relaunch();
      await pumpEventQueue();

      expect(platform.queuedEvents, isEmpty);
    });

    test('failing to send them is reported, silently when offline, and never fails init', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      backend.answer('POST', '/events/devices/', FakeBackend.networkError);
      await queue('app_opened');

      await init(storedTokens: returningUser);
      await pumpEventQueue();

      final details = reported.single;
      expect(details.exception, isA<NotificationBackendException>());
      expect(details.library, 'notification_backend');
      expect(details.silent, isTrue);
      expect(platform.queuedEvents, hasLength(1));
    });

    test('the backend rate limited are sent again once the wait has passed, and not before', () {
      fakeAsync((async) {
        final reported = <FlutterErrorDetails>[];
        final originalOnError = FlutterError.onError;
        FlutterError.onError = reported.add;
        addTearDown(() => FlutterError.onError = originalOnError);
        notificationBackend = NotificationBackend(retryDelays: instantRetryDelays);
        backend.answer('POST', '/events/devices/', () => FakeBackend.rateLimited(30), times: 1);
        queue('app_opened');
        init(storedTokens: returningUser);
        async.elapse(const Duration(seconds: 1));

        expect(backend.eventRequests('devices'), hasLength(1));
        expect(platform.queuedEvents, hasLength(1));
        expect(reported.single.silent, isTrue);

        async.elapse(const Duration(seconds: 28));
        expect(backend.eventRequests('devices'), hasLength(1));

        async.elapse(const Duration(seconds: 1));
        expect(backend.eventRequests('devices'), hasLength(2));
        expect(platform.queuedEvents, isEmpty);
      });
    });

    test('a rate-limited send is not tried again after dispose', () {
      fakeAsync((async) {
        final originalOnError = FlutterError.onError;
        FlutterError.onError = (_) {};
        addTearDown(() => FlutterError.onError = originalOnError);
        notificationBackend = NotificationBackend(retryDelays: instantRetryDelays);
        backend.answer('POST', '/events/devices/', () => FakeBackend.rateLimited(30), times: 1);
        queue('app_opened');
        init(storedTokens: returningUser);
        async.elapse(const Duration(seconds: 1));

        notificationBackend.dispose();
        async.elapse(const Duration(minutes: 2));

        expect(backend.eventRequests('devices'), hasLength(1));
        expect(platform.queuedEvents, hasLength(1));
      });
    });

    test('a round after a re-init with another application sends under that application', () async {
      final firstAnswer = Completer<void>();
      backend.answer(
        'POST',
        '/events/devices/',
        () => firstAnswer.future.then((_) => http.Response('', 204)),
        times: 1,
      );
      platform.token = 'device-token';
      await queue('first');
      await init(storedTokens: {...returningUser, scopeSPKey: '$applicationId@notifications.example.com'});
      await pumpEventQueue();

      await queue('second', stampedWith: null);
      await backend.run(() => notificationBackend.init(applicationId: 'other-app', baseUrl: baseUrl));
      firstAnswer.complete();
      await pumpEventQueue();

      final secondRound = backend.eventRequests('devices').last.body;
      expect(secondRound['application_id'], 'other-app');
      expect(secondRound['subscription_id'], 'subscription-uuid');
    });

    test('a failing native queue is reported and does not stop later sends', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.pendingEventsError = PlatformException(code: 'unavailable');
      await queue('app_opened');

      await init(storedTokens: returningUser);
      await pumpEventQueue();

      expect(reported.single.exception, isA<PlatformException>());
      expect(backend.eventRequests('devices'), isEmpty);

      platform.pendingEventsError = null;
      await notificationBackend.askForPermission();
      await pumpEventQueue();

      expect(backend.eventRequests('devices'), hasLength(1));
      expect(platform.queuedEvents, isEmpty);
    });

    test('a batch that could not be removed after sending stays queued and is reported', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.removeEventsError = PlatformException(code: 'unavailable');
      await queue('app_opened');

      await init(storedTokens: returningUser);
      await pumpEventQueue();

      expect(backend.eventRequests('devices'), hasLength(1));
      expect(reported.single.exception, isA<PlatformException>());
      expect(platform.queuedEvents, hasLength(1));
    });

    test('a send asked for while one runs waits for it, so no batch is sent twice', () async {
      final firstAnswer = Completer<void>();
      backend.answer(
        'POST',
        '/events/devices/',
        () => firstAnswer.future.then((_) => http.Response('', 204)),
        times: 1,
      );
      await queue('first');
      await init(storedTokens: returningUser);
      await pumpEventQueue();

      await queue('second');
      platform.permissionToken = 'device-token';
      await notificationBackend.askForPermission();
      await pumpEventQueue();
      expect(sentEventTypes(), [['first']]);

      firstAnswer.complete();
      await pumpEventQueue();

      expect(sentEventTypes(), [['first'], ['second']]);
      expect(platform.queuedEvents, isEmpty);
    });
  });

  group('device events', () {
    List<Object?> sentDeviceEventTypes() => [
          for (final request in backend.eventRequests('devices'))
            for (final event in request.body['events'] as List) (event as Map)['event_type'],
        ];

    // Flutter's states in order; AppLifecycleListener only accepts steps
    // between neighbours.
    const states = [
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ];

    /// Steps the app's lifecycle state to [state] one neighbour at a time.
    Future<void> moveApp(AppLifecycleState state) async {
      var index = states.indexOf(binding.lifecycleState ?? AppLifecycleState.resumed);
      final target = states.indexOf(state);
      while (index != target) {
        index += target > index ? 1 : -1;
        binding.handleAppLifecycleStateChanged(states[index]);
      }
      await pumpEventQueue();
    }

    setUp(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    tearDown(() => moveApp(AppLifecycleState.resumed));

    test('a launch reports the app opened once', () async {
      await init(storedTokens: returningUser);
      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));
      await pumpEventQueue();

      expect(sentDeviceEventTypes(), ['app_opened']);
      expect(backend.eventRequests('devices').single.body['subscription_id'], 'existing-subscription');
    });

    test('coming back from the background reports the app opened again', () async {
      await init(storedTokens: returningUser);

      await moveApp(AppLifecycleState.paused);
      await moveApp(AppLifecycleState.resumed);

      expect(sentDeviceEventTypes(), ['app_opened', 'app_opened']);
    });

    test('a resume after a system dialog or Notification Center is not an opening', () async {
      await init(storedTokens: returningUser);

      await moveApp(AppLifecycleState.inactive);
      await moveApp(AppLifecycleState.resumed);

      expect(sentDeviceEventTypes(), ['app_opened']);
    });

    test('a launch in the background is not an opening', () async {
      await moveApp(AppLifecycleState.paused);

      await init(storedTokens: returningUser);

      expect(sentDeviceEventTypes(), isEmpty);
    });

    test('permission changes are reported on launch and resume, and only changes', () async {
      platform.token = 'device-token';
      platform.permission = NotificationPermission.granted;
      await init(storedTokens: returningUser);
      await moveApp(AppLifecycleState.inactive);
      await moveApp(AppLifecycleState.resumed);

      platform.token = null;
      platform.permission = NotificationPermission.denied;
      await moveApp(AppLifecycleState.inactive);
      await moveApp(AppLifecycleState.resumed);

      expect(sentDeviceEventTypes(), ['app_opened', 'permission_granted', 'permission_denied']);
    });

    test('askForPermission reports the answer', () async {
      await init(storedTokens: returningUser);
      platform.permissionToken = 'device-token';
      platform.permission = NotificationPermission.granted;

      await notificationBackend.askForPermission();
      await pumpEventQueue();

      expect(sentDeviceEventTypes(), ['app_opened', 'permission_granted']);
    });

    test('a new token in place of the one sent reports token_refreshed', () async {
      platform.token = 'rotated-token';

      await init(storedTokens: returningUser);

      expect(sentDeviceEventTypes(), ['token_refreshed', 'app_opened']);
      final update = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
      expect(update.single.body['provider_token'], 'rotated-token');
    });

    test('a first token is not a refresh', () async {
      platform.token = 'device-token';

      await init();

      expect(sentDeviceEventTypes(), isNot(contains('token_refreshed')));
    });

    test('a refresh whose write failed is not reported, so the retry reports it once', () async {
      platform.token = 'rotated-token';
      backend.answer(
        'PUT',
        '/subscriptions/existing-subscription/update_info/',
        () => FakeBackend.json(500, {'detail': 'Server error'}),
        times: 1,
      );

      await expectReported(() => init(storedTokens: returningUser), isA<NotificationBackendException>());
      expect(sentDeviceEventTypes(), ['app_opened']);

      await moveApp(AppLifecycleState.inactive);
      await moveApp(AppLifecycleState.resumed);

      expect(sentDeviceEventTypes(), ['app_opened', 'token_refreshed']);
    });

    test('on iOS, notifications shown in the background are looked for under the subscription', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      await init(storedTokens: returningUser);

      expect(platform.reportDeliveredNotificationsCalls, ['existing-subscription']);
    });

    test('on Android, they are not looked for', () async {
      await init(storedTokens: returningUser);

      expect(platform.reportDeliveredNotificationsCalls, isEmpty);
    });

    test('failing to record them is reported and never fails init', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.queueEventError = PlatformException(code: 'failed');

      await init(storedTokens: returningUser);

      expect(reported, isNotEmpty);
      expect(reported.map((details) => details.library), everyElement('notification_backend'));
      expect(backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/'), hasLength(1));
    });
  });

  group('foreground notifications', () {
    test("keep the platform's default unless init chooses", () async {
      await init();

      expect(platform.showInForegroundCalls, [null]);
    });

    test('follow the choice of every init', () async {
      useInMemoryPreferences({});
      await backend.run(() => notificationBackend.init(
            applicationId: applicationId,
            baseUrl: baseUrl,
            showNotificationsInForeground: true,
          ));
      await backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));

      expect(platform.showInForegroundCalls, [true, null]);
    });

    test("can't fail init", () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.setShowInForegroundError = PlatformException(code: 'write_failed');

      await init();

      expect(reported.single.exception, isA<PlatformException>());
      expect(await storedValue(recipientSPKey), 'recipient-uuid');
    });
  });

  group('catching up failed writes', () {
    late List<FlutterErrorDetails> reported;

    setUp(() {
      DeviceEventRecorder.resetVisit(alreadyOpened: true);
      reported = [];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
    });

    /// Runs [body] in fake time, on an instance created inside it: one
    /// created outside chains its writes on a future of the real zone, which
    /// fakeAsync never runs.
    void inFakeTime(void Function(FakeAsync async) body) {
      fakeAsync((async) {
        notificationBackend = NotificationBackend(retryDelays: instantRetryDelays);
        body(async);
        notificationBackend.dispose();
      });
    }

    String? stored(FakeAsync async, String key) {
      String? value;
      storedValue(key).then((storedValue) => value = storedValue);
      async.flushMicrotasks();
      return value;
    }

    List<RecordedRequest> recipientUpdates() => backend.requestsTo('PUT', '/recipients/existing-recipient/update_info/');

    test('a rate-limited init is sent again once the wait has passed, and not before', () {
      inFakeTime((async) {
        platform.token = 'device-token';
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', () => FakeBackend.rateLimited(30), times: 1);
        init(storedTokens: returningUser, recipientData: RecipientData(metadata: {'plan': 'free'}));
        async.elapse(const Duration(seconds: 1));

        expect(recipientUpdates(), hasLength(1));
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), isEmpty);
        expect(reported.single.silent, isTrue);

        async.elapse(const Duration(seconds: 28));
        expect(recipientUpdates(), hasLength(1));

        async.elapse(const Duration(seconds: 2));
        expect(recipientUpdates(), hasLength(2));
        expect(recipientUpdates().last.body['metadata'], {'plan': 'free'});
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(1));
        expect(reported, hasLength(1));
      });
    });

    test('sends the latest init values, not those of the init that failed', () {
      inFakeTime((async) {
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', () => FakeBackend.rateLimited(30), times: 1);
        init(storedTokens: returningUser, recipientData: RecipientData(metadata: {'plan': 'free'}));
        async.elapse(const Duration(seconds: 1));

        backend.run(() => notificationBackend.init(
              applicationId: applicationId,
              baseUrl: baseUrl,
              recipientData: RecipientData(metadata: {'plan': 'paid'}),
            ));
        async.elapse(const Duration(seconds: 1));
        // The wait wasn't over, so that init sent nothing either.
        expect(recipientUpdates(), hasLength(1));

        async.elapse(const Duration(seconds: 31));
        expect(recipientUpdates(), hasLength(2));
        expect(recipientUpdates().last.body['metadata'], {'plan': 'paid'});
      });
    });

    test('while offline, waits longer after every failed try and starts over after a success', () {
      inFakeTime((async) {
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', FakeBackend.networkError);
        init(storedTokens: returningUser);
        async.elapse(const Duration(seconds: 1));
        expect(reported, hasLength(1));
        expect(reported.single.silent, isTrue);

        // Tries at 30 s, then 60 s and 120 s after the try before.
        async.elapse(const Duration(seconds: 30));
        expect(reported, hasLength(2));
        async.elapse(const Duration(seconds: 58));
        expect(reported, hasLength(2));
        async.elapse(const Duration(seconds: 2));
        expect(reported, hasLength(3));

        backend.answer('PUT', '/recipients/existing-recipient/update_info/', () => http.Response('', 204));
        async.elapse(const Duration(seconds: 120));
        expect(reported, hasLength(3));
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(1));

        backend.answer('PUT', '/recipients/existing-recipient/update_info/', FakeBackend.networkError, times: 3);
        backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));
        async.elapse(const Duration(seconds: 1));
        expect(reported, hasLength(4));
        async.elapse(const Duration(seconds: 30));
        expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(2));
      });
    });

    test('never waits more than 15 minutes between tries', () {
      inFakeTime((async) {
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', FakeBackend.networkError);
        init(storedTokens: returningUser);
        async.elapse(const Duration(hours: 1));
        final triesInTheFirstHour = reported.length;

        async.elapse(const Duration(hours: 1));
        expect(reported.length - triesInTheFirstHour, 4);
      });
    });

    test('a refusal that would happen again is reported, not sent again', () {
      inFakeTime((async) {
        backend.answer(
          'PUT',
          '/recipients/existing-recipient/update_info/',
          () => FakeBackend.json(400, {'application_id': ['Application not found.']}),
        );
        init(storedTokens: returningUser);
        async.elapse(const Duration(hours: 1));

        expect(recipientUpdates(), hasLength(1));
        expect(reported.single.silent, isFalse);
        expect((reported.single.exception as NotificationBackendException).isInvalidApplication, isTrue);
      });
    });

    test('registers an anonymous recipient whose register failed', () {
      inFakeTime((async) {
        backend.answer('POST', '/recipients/register/', FakeBackend.networkError, times: 1);
        init();
        async.elapse(const Duration(seconds: 1));
        expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(1));
        expect(stored(async, recipientSPKey), isNull);

        async.elapse(const Duration(seconds: 30));
        expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(2));
        expect(stored(async, recipientSPKey), 'recipient-uuid');
      });
    });

    test('finishes a failed logout', () {
      inFakeTime((async) {
        platform.token = 'device-token';
        init(storedTokens: {...returningUser, recipientExternalIdSPKey: 'user-1'}, externalId: 'user-1');
        async.elapse(const Duration(seconds: 1));
        backend.answer('POST', '/recipients/register/', FakeBackend.networkError, times: 1);
        backend.recipientUuid = 'anonymous-recipient';
        backend.subscriptionUuid = 'existing-subscription';
        backend.registerStatus = 200;
        notificationBackend.logout();
        async.elapse(const Duration(seconds: 1));
        expect(stored(async, pendingLogoutRecipientSPKey), 'existing-recipient');

        async.elapse(const Duration(seconds: 30));
        expect(stored(async, pendingLogoutRecipientSPKey), isNull);
        expect(stored(async, recipientSPKey), 'anonymous-recipient');
        expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['recipient_id'], 'anonymous-recipient');
      });
    });

    test('askForPermission answers true while its write was rate limited, and the write follows', () {
      inFakeTime((async) {
        init();
        async.elapse(const Duration(seconds: 1));
        platform.permissionToken = 'device-token';
        backend.answer('POST', '/subscriptions/register/', () => FakeBackend.rateLimited(30), times: 1);
        bool? granted;
        notificationBackend.askForPermission().then((answer) => granted = answer);
        async.elapse(const Duration(seconds: 1));
        expect(granted, isTrue);
        expect(stored(async, subscriptionSPKey), isNull);

        platform.token = 'device-token';
        async.elapse(const Duration(seconds: 30));
        expect(stored(async, subscriptionSPKey), 'subscription-uuid');
      });
    });

    test('a failed resume sync is caught up', () {
      inFakeTime((async) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        platform.token = 'device-token';
        init(storedTokens: returningUser);
        async.elapse(const Duration(seconds: 1));
        platform.token = 'rotated-token';
        backend.answer('PUT', '/subscriptions/existing-subscription/update_info/', () => FakeBackend.json(503, {}), times: 3);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        async.elapse(const Duration(seconds: 1));
        expect(reported, hasLength(1));

        async.elapse(const Duration(seconds: 30));
        final updates = backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/');
        expect(updates.last.body['provider_token'], 'rotated-token');
        expect(stored(async, lastSeenDeviceTokenSPKey), 'rotated-token');
      });
    });

    test('a write failing after dispose is not sent again', () {
      inFakeTime((async) {
        final answer = Completer<http.Response>();
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', () => answer.future);
        init(storedTokens: returningUser);
        async.elapse(const Duration(seconds: 1));
        expect(recipientUpdates(), hasLength(1));

        notificationBackend.dispose();
        answer.completeError(http.ClientException('Connection reset'));
        async.elapse(const Duration(seconds: 1));
        // The client's own retries within the call, which were already under way.
        final sentByTheCall = backend.requests.length;
        async.elapse(const Duration(hours: 1));

        expect(reported.single.silent, isTrue);
        expect(backend.requests, hasLength(sentByTheCall));
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('an events send rate limited after dispose is not tried again', () {
      inFakeTime((async) {
        final answer = Completer<http.Response>();
        backend.answer('POST', '/events/devices/', () => answer.future, times: 1);
        platform.queueEvent(endpoint: 'devices', subscriptionId: 'existing-subscription', event: deviceEvent('app_opened'));
        init(storedTokens: returningUser);
        async.elapse(const Duration(seconds: 1));

        notificationBackend.dispose();
        answer.complete(FakeBackend.rateLimited(30));
        async.elapse(const Duration(minutes: 2));

        expect(backend.eventRequests('devices'), hasLength(1));
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('a catch-up due while a new init sets up leaves the write to that init', () {
      inFakeTime((async) {
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', FakeBackend.networkError, times: 3);
        init(storedTokens: returningUser, recipientData: RecipientData(metadata: {'plan': 'free'}));
        async.elapse(const Duration(seconds: 10));
        expect(recipientUpdates(), hasLength(3));

        final setUpGate = Completer<void>();
        platform.setShowInForegroundGate = setUpGate.future;
        backend.run(() => notificationBackend.init(
              applicationId: applicationId,
              baseUrl: baseUrl,
              recipientData: RecipientData(metadata: {'plan': 'paid'}),
            ));
        // The catch-up is due at 30 s, while the new setup waits.
        async.elapse(const Duration(seconds: 25));
        platform.setShowInForegroundGate = null;
        setUpGate.complete();
        async.elapse(const Duration(hours: 1));

        final sentAfterTheFailure = recipientUpdates().skip(3).map((request) => request.body['metadata']);
        expect(sentAfterTheFailure, [
          {'plan': 'paid'}
        ]);
      });
    });

    test('a write that succeeds after a failed one cancels its catch-up, even before the failed one finished', () {
      inFakeTime((async) {
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', FakeBackend.networkError, times: 3);
        // Holds the failed init in its device events, after its write.
        final recordingGate = Completer<void>();
        platform.permissionStatusGate = recordingGate.future;
        init(storedTokens: returningUser);
        async.elapse(const Duration(seconds: 1));

        backend.run(() => notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl));
        async.elapse(const Duration(seconds: 1));
        expect(recipientUpdates(), hasLength(4));

        platform.permissionStatusGate = null;
        recordingGate.complete();
        async.elapse(const Duration(hours: 1));

        expect(recipientUpdates(), hasLength(4));
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('dispose cancels a waiting catch-up', () {
      inFakeTime((async) {
        backend.answer('PUT', '/recipients/existing-recipient/update_info/', () => FakeBackend.rateLimited(30), times: 1);
        init(storedTokens: returningUser);
        async.elapse(const Duration(seconds: 1));

        notificationBackend.dispose();
        async.elapse(const Duration(minutes: 2));

        expect(recipientUpdates(), hasLength(1));
      });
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

    test('reports a native failure and returns null', () async {
      await init();
      platform.token = 'device-token';
      platform.getTokenError = PlatformException(code: 'unavailable');

      String? token = 'not read';
      await expectReported(() async => token = await notificationBackend.getToken(), isA<PlatformException>());
      expect(token, isNull);
    });
  });

  group('app resume', () {
    Future<void> resumeApp() async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
    }

    setUp(() {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      DeviceEventRecorder.resetVisit(alreadyOpened: true);
    });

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

    test('sends queued events', () async {
      await init(storedTokens: returningUser);
      await pumpEventQueue();
      await platform.queueEvent(endpoint: 'devices', subscriptionId: 'existing-subscription', event: deviceEvent('app_opened'));

      await resumeApp();

      expect(backend.eventRequests('devices'), hasLength(1));
      expect(platform.queuedEvents, isEmpty);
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

    test('registers the device when notifications were enabled in Settings', () async {
      await init();
      backend.requests.clear();

      platform.token = 'device-token';
      await resumeApp();

      expect(backend.requestsTo('POST', '/subscriptions/register/').single.body['provider_token'], 'device-token');
    });

    test('sends nothing when nothing changed', () async {
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      backend.requests.clear();

      await resumeApp();

      expect(backend.requests, isEmpty);
    });

    test('does nothing while notifications stay disabled', () async {
      await init();
      backend.requests.clear();

      await resumeApp();

      expect(backend.requests, isEmpty);
    });

    test('ignores a resume while init is still setting up', () async {
      useInMemoryPreferences();

      await backend.run(() async {
        final initializing = notificationBackend.init(applicationId: applicationId, baseUrl: baseUrl);
        await resumeApp();
        await initializing;
      });

      expect(backend.requestsTo('POST', '/recipients/register/'), hasLength(1));
    });

    test('reports sync errors to FlutterError.onError instead of throwing', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.token = 'device-token';
      await init(storedTokens: returningUser);

      platform.token = 'rotated-token';
      backend.answer('PUT', '/subscriptions/existing-subscription/update_info/', () => FakeBackend.json(500, {}));
      await resumeApp();
      backend.answer('PUT', '/subscriptions/existing-subscription/update_info/', FakeBackend.networkError);
      await resumeApp();

      expect(reported.map((details) => details.library), everyElement('notification_backend'));
      expect(reported.map((details) => details.exception), everyElement(isA<NotificationBackendException>()));
      // Being offline is expected, so only that one is silent.
      expect(reported.map((details) => details.silent), [false, true]);
    });

    test('reports a rate-limited sync silently, and waits before sending again', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.token = 'device-token';
      await init(storedTokens: returningUser);

      platform.token = 'rotated-token';
      backend.answer('PUT', '/subscriptions/existing-subscription/update_info/', () => FakeBackend.rateLimited(30));
      await resumeApp();
      await resumeApp();

      expect(reported.map((details) => details.silent), [true, true]);
      expect(
        reported.map((details) => details.exception),
        everyElement(isA<NotificationBackendException>().having((error) => error.isRateLimited, 'isRateLimited', isTrue)),
      );
      // The check-in from init, then the first resume; the second one waited.
      expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), hasLength(2));
    });

    test('finishes a failed logout before syncing', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.token = 'device-token';
      await init(storedTokens: returningUser);
      backend.answer('POST', '/recipients/register/', FakeBackend.networkError);
      await expectReported(() => notificationBackend.logout(), isA<NotificationBackendException>());
      backend.requests.clear();

      platform.token = 'rotated-token';
      await resumeApp();
      expect(reported.single.exception, isA<NotificationBackendException>());
      expect(backend.requests.where((request) => !request.path.endsWith('/recipients/register/')), isEmpty);

      backend.answer('POST', '/recipients/register/', () => FakeBackend.json(201, {'uuid': 'anonymous-recipient'}));
      await resumeApp();

      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'anonymous-recipient');
      expect(register.single.body['provider_token'], 'rotated-token');
      expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), isEmpty);
      expect(await storedValue(pendingLogoutRecipientSPKey), isNull);
    });

    test('moves the device to the user a failed init named before syncing', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.token = 'device-token';
      backend.answer('POST', '/recipients/register/', FakeBackend.networkError);
      await expectReported(
        () => init(storedTokens: {...returningUser, recipientExternalIdSPKey: 'user-1'}, externalId: 'user-2'),
        isA<NotificationBackendException>(),
      );
      backend.requests.clear();

      platform.token = 'rotated-token';
      await resumeApp();
      expect(reported.single.exception, isA<NotificationBackendException>());
      expect(backend.requests.where((request) => !request.path.endsWith('/recipients/register/')), isEmpty);

      backend.answer('POST', '/recipients/register/', () => FakeBackend.json(200, {'uuid': 'user-2-recipient'}));
      await resumeApp();

      final register = backend.requestsTo('POST', '/subscriptions/register/');
      expect(register.single.body['recipient_id'], 'user-2-recipient');
      expect(register.single.body['provider_token'], 'rotated-token');
      expect(backend.requestsTo('PUT', '/subscriptions/existing-subscription/update_info/'), isEmpty);
    });

    test('stops after dispose', () async {
      await init();
      notificationBackend.dispose();
      backend.requests.clear();

      platform.token = 'device-token';
      await resumeApp();

      expect(backend.requests, isEmpty);
    });
  });
}

/// Passes requests on to [_inner] and records whether it was closed.
class _ClosingClient extends http.BaseClient {
  _ClosingClient(this._inner);

  final http.Client _inner;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _inner.send(request);

  @override
  void close() => closed = true;
}
