import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/src/device_events.dart';
import 'package:notification_backend/src/events.dart';
import 'package:notification_backend/src/state_store.dart';

import 'helpers/fake_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeNotificationBackendPlatform platform;
  late StateStore stateStore;
  late DeviceEventRecorder recorder;
  String? subscriptionId;

  final openedAt = DateTime.utc(2026, 10, 7, 9, 30);

  setUp(() async {
    DeviceEventRecorder.resetVisit();
    platform = FakeNotificationBackendPlatform();
    NotificationBackendPlatform.instance = platform;
    useInMemoryPreferences({});
    stateStore = StateStore();
    await stateStore.load();
    subscriptionId = 'subscription-id';
    recorder = DeviceEventRecorder(stateStore: () => stateStore, readSubscriptionId: () async => subscriptionId);
  });

  List<String?> queuedTypes() => [for (final queued in platform.queuedEvents) queued.event['event_type'] as String?];

  group('app_opened', () {
    test('is queued once the app became visible, at that time', () async {
      DeviceEventRecorder.appBecameVisible(openedAt);

      await recorder.recordPending();

      final queued = platform.queuedEvents.single;
      expect(queued.endpoint, 'devices');
      expect(queued.subscriptionId, 'subscription-id');
      expect(queued.event, {'event_type': 'app_opened', 'occurred_at': occurredAt(openedAt)});
    });

    test('is queued once per visit', () async {
      DeviceEventRecorder.appBecameVisible(openedAt);
      await recorder.recordPending();

      DeviceEventRecorder.appBecameVisible(openedAt.add(const Duration(minutes: 1)));
      await recorder.recordPending();

      expect(queuedTypes(), ['app_opened']);
    });

    test('is queued again after the app was in the background', () async {
      DeviceEventRecorder.appBecameVisible(openedAt);
      await recorder.recordPending();

      DeviceEventRecorder.appHidden();
      DeviceEventRecorder.appBecameVisible(openedAt.add(const Duration(minutes: 1)));
      await recorder.recordPending();

      expect(queuedTypes(), ['app_opened', 'app_opened']);
    });

    test('is not queued without the app becoming visible', () async {
      await recorder.recordPending();

      expect(queuedTypes(), isEmpty);
    });
  });

  group('permission', () {
    test('reports the first reading', () async {
      platform.permission = NotificationPermission.granted;

      await recorder.checkPermission(openedAt);

      expect(platform.queuedEvents.single.event, {'event_type': 'permission_granted', 'occurred_at': occurredAt(openedAt)});
    });

    test('reports only changes', () async {
      platform.permission = NotificationPermission.granted;
      await recorder.checkPermission(openedAt);
      await recorder.checkPermission(openedAt);

      platform.permission = NotificationPermission.denied;
      await recorder.checkPermission(openedAt);
      platform.permission = NotificationPermission.provisional;
      await recorder.checkPermission(openedAt);

      expect(queuedTypes(), ['permission_granted', 'permission_denied', 'permission_provisional']);
    });

    test('never reports not determined, but remembers it', () async {
      platform.permission = NotificationPermission.granted;
      await recorder.checkPermission(openedAt);

      platform.permission = NotificationPermission.notDetermined;
      await recorder.checkPermission(openedAt);
      platform.permission = NotificationPermission.granted;
      await recorder.checkPermission(openedAt);

      expect(queuedTypes(), ['permission_granted', 'permission_granted']);
    });

    test('remembers the last reading across launches', () async {
      platform.permission = NotificationPermission.denied;
      await recorder.checkPermission(openedAt);

      final relaunchedStore = StateStore();
      await relaunchedStore.load();
      final relaunched = DeviceEventRecorder(stateStore: () => relaunchedStore, readSubscriptionId: () async => subscriptionId);
      await relaunched.checkPermission(openedAt);

      expect(queuedTypes(), ['permission_denied']);
      expect(await relaunchedStore.getValue(key: lastPermissionSPKey), 'denied');
    });

    test('checks running at once report a change once', () async {
      platform.permission = NotificationPermission.granted;

      await Future.wait([recorder.checkPermission(openedAt), recorder.checkPermission(openedAt), recorder.recordPending()]);

      expect(queuedTypes(), ['permission_granted']);
    });

    test('a change that could not be queued is reported, not thrown, and tried again', () async {
      final reported = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = originalOnError);
      platform.permission = NotificationPermission.granted;
      platform.queueEventError = PlatformException(code: 'failed');

      await recorder.checkPermission(openedAt);

      expect(reported.single.exception, isA<PlatformException>());
      expect(reported.single.library, 'notification_backend');

      platform.queueEventError = null;
      await recorder.checkPermission(openedAt);

      expect(queuedTypes(), ['permission_granted']);
    });

    test('stamps events with the subscription, or none before there is one', () async {
      subscriptionId = null;
      platform.permission = NotificationPermission.denied;

      await recorder.checkPermission(openedAt);

      expect(platform.queuedEvents.single.subscriptionId, isNull);
    });
  });

  test('token_refreshed is queued at the given time', () async {
    await recorder.tokenRefreshed(openedAt);

    expect(platform.queuedEvents.single.event, {'event_type': 'token_refreshed', 'occurred_at': occurredAt(openedAt)});
  });
}
