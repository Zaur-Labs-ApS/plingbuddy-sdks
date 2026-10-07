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
}
