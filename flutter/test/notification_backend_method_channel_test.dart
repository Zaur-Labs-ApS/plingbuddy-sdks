import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/notification_backend_method_channel.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';

/// An implementation written before `shareState` existed.
class _PlatformWithoutShareState extends NotificationBackendPlatform {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  MethodChannelNotificationBackend platform = MethodChannelNotificationBackend();
  const MethodChannel channel = MethodChannel('notification_backend');

  final List<MethodCall> calls = [];
  Object? nativeResult;

  setUp(() {
    calls.clear();
    nativeResult = '42';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
          calls.add(methodCall);
          return nativeResult;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('askForPermission', () {
    test('returns the token from the native side', () async {
      expect(await platform.askForPermission(), '42');
    });

    test('returns null when permission is not granted', () async {
      nativeResult = null;
      expect(await platform.askForPermission(), isNull);
    });

    test('sends null settings texts by default', () async {
      await platform.askForPermission();

      expect(calls.single.method, 'askForPermission');
      expect(calls.single.arguments, {
        'settingsTitle': null,
        'settingsMessage': null,
        'settingsOpenButton': null,
        'settingsCancelButton': null,
      });
    });

    test('sends the settings texts', () async {
      await platform.askForPermission(
        settingsTitle: 'Title',
        settingsMessage: 'Message',
        settingsOpenButton: 'Open',
        settingsCancelButton: 'Cancel',
      );

      expect(calls.single.arguments, {
        'settingsTitle': 'Title',
        'settingsMessage': 'Message',
        'settingsOpenButton': 'Open',
        'settingsCancelButton': 'Cancel',
      });
    });
  });

  group('getToken', () {
    test('returns the token from the native side', () async {
      expect(await platform.getToken(), '42');
      expect(calls.single.method, 'getToken');
      expect(calls.single.arguments, isNull);
    });

    test('returns null when not authorized', () async {
      nativeResult = null;
      expect(await platform.getToken(), isNull);
    });
  });

  group('getApnsEnvironment', () {
    test('returns the environment from the native side', () async {
      nativeResult = 'production';

      expect(await platform.getApnsEnvironment(), 'production');
      expect(calls.single.method, 'getApnsEnvironment');
      expect(calls.single.arguments, isNull);
    });
  });

  group('getOperatingSystemVersion', () {
    test('returns the version from the native side', () async {
      nativeResult = '14';

      expect(await platform.getOperatingSystemVersion(), '14');
      expect(calls.single.method, 'getOperatingSystemVersion');
      expect(calls.single.arguments, isNull);
    });

    test('returns null when the native side has none', () async {
      nativeResult = null;
      expect(await platform.getOperatingSystemVersion(), isNull);
    });
  });

  group('getLocaleAndTimezone', () {
    test('returns the values from the native side', () async {
      nativeResult = {'language': 'da-DK', 'country': 'DK', 'timezone': 'Europe/Copenhagen'};

      final values = await platform.getLocaleAndTimezone();

      expect(calls.single.method, 'getLocaleAndTimezone');
      expect(calls.single.arguments, isNull);
      expect(values.language, 'da-DK');
      expect(values.country, 'DK');
      expect(values.timezone, 'Europe/Copenhagen');
    });

    test('takes missing and null values as none', () async {
      nativeResult = {'timezone': 'Europe/Oslo', 'country': null};

      final values = await platform.getLocaleAndTimezone();

      expect(values.language, isNull);
      expect(values.country, isNull);
      expect(values.timezone, 'Europe/Oslo');
    });

    test('takes no answer as no values', () async {
      nativeResult = null;

      final values = await platform.getLocaleAndTimezone();

      expect(values.language, isNull);
      expect(values.country, isNull);
      expect(values.timezone, isNull);
    });
  });

  group('shareState', () {
    test('sends the ids to the native side', () async {
      nativeResult = null;

      await platform.shareState(applicationId: 'app-id', baseUrl: 'https://example.com/', subscriptionId: 'subscription-id');

      expect(calls.single.method, 'shareState');
      expect(calls.single.arguments, {
        'applicationId': 'app-id',
        'baseUrl': 'https://example.com/',
        'subscriptionId': 'subscription-id',
      });
    });

    test('sends a null subscription id to remove the state', () async {
      nativeResult = null;

      await platform.shareState(applicationId: 'app-id', baseUrl: 'https://example.com/');

      expect((calls.single.arguments as Map)['subscriptionId'], isNull);
    });

    test('does nothing by default, since the extension is optional', () async {
      await expectLater(
        _PlatformWithoutShareState().shareState(applicationId: 'app-id', baseUrl: 'https://example.com/'),
        completes,
      );
    });
  });

  group('setShowInForeground', () {
    test('sends the choice', () async {
      await platform.setShowInForeground(true);
      await platform.setShowInForeground(null);

      expect(calls.map((call) => call.method), ['setShowInForeground', 'setShowInForeground']);
      expect(calls.map((call) => call.arguments), [
        {'show': true},
        {'show': null},
      ]);
    });
  });

  group('getPermissionStatus', () {
    test('reads each status by name', () async {
      for (final status in NotificationPermission.values) {
        nativeResult = status.name;
        expect(await platform.getPermissionStatus(), status);
      }
    });

    test('takes a status it doesn\'t know as not decided', () async {
      nativeResult = 'somethingNew';
      expect(await platform.getPermissionStatus(), NotificationPermission.notDetermined);
    });
  });

  group('reportDeliveredNotifications', () {
    test('sends the subscription id and returns how many were queued', () async {
      nativeResult = 2;

      expect(await platform.reportDeliveredNotifications(subscriptionId: 'subscription-id'), 2);
      expect(calls.single.method, 'reportDeliveredNotifications');
      expect(calls.single.arguments, {'subscriptionId': 'subscription-id'});
    });

    test('counts no answer as none', () async {
      nativeResult = null;
      expect(await platform.reportDeliveredNotifications(), 0);
    });
  });

  group('event queue', () {
    test('queueEvent sends the event and returns its name', () async {
      nativeResult = 'event-name';

      final name = await platform.queueEvent(
        endpoint: 'devices',
        subscriptionId: 'subscription-id',
        event: {'event_type': 'app_opened'},
      );

      expect(name, 'event-name');
      expect(calls.single.method, 'queueEvent');
      expect(calls.single.arguments, {
        'endpoint': 'devices',
        'subscriptionId': 'subscription-id',
        'event': {'event_type': 'app_opened'},
      });
    });

    test('pendingEvents reads the queued events', () async {
      nativeResult = [
        {
          'name': 'event-name',
          'endpoint': 'notifications',
          'subscriptionId': null,
          'event': {'notification_id': 'notification-id', 'event_type': 'received'},
        },
      ];

      final events = await platform.pendingEvents();

      expect(events.single.name, 'event-name');
      expect(events.single.endpoint, 'notifications');
      expect(events.single.subscriptionId, isNull);
      expect(events.single.event, {'notification_id': 'notification-id', 'event_type': 'received'});
    });

    test('removeEvents sends the names', () async {
      nativeResult = null;

      await platform.removeEvents(['first', 'second']);

      expect(calls.single.method, 'removeEvents');
      expect(calls.single.arguments, {'names': ['first', 'second']});
    });
  });
}
