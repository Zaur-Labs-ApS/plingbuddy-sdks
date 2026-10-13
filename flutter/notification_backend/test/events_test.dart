import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/src/events.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';

import 'helpers/fake_backend.dart';

const applicationId = 'app-id';
const subscriptionId = 'subscription-id';
final baseUrl = Uri.parse('https://notifications.example.com/push/');

void main() {
  group('occurredAt', () {
    final instant = DateTime.utc(2026, 10, 7, 9, 30, 0, 123);

    test('has milliseconds and the offset it was given', () {
      expect(occurredAt(instant, offset: const Duration(hours: 2)), '2026-10-07T11:30:00.123+02:00');
      expect(occurredAt(instant, offset: Duration.zero), '2026-10-07T09:30:00.123Z');
    });

    test('writes negative and half-hour offsets', () {
      expect(occurredAt(instant, offset: const Duration(hours: -3, minutes: -30)), '2026-10-07T06:00:00.123-03:30');
      expect(occurredAt(instant, offset: const Duration(hours: 5, minutes: 30)), '2026-10-07T15:00:00.123+05:30');
    });

    test("uses the device's offset by default", () {
      final local = instant.toLocal();

      expect(occurredAt(instant), occurredAt(instant, offset: local.timeZoneOffset));
    });
  });

  group('EventService', () {
    late FakeBackend backend;
    late FakeNotificationBackendPlatform platform;
    late EventService service;

    setUp(() {
      backend = FakeBackend();
      platform = FakeNotificationBackendPlatform();
      NotificationBackendPlatform.instance = platform;
      service = EventService(applicationId: applicationId, baseUrl: baseUrl, client: backend.backendClient());
    });

    Future<void> queue(String endpoint, Map<String, Object?> event, {String? stampedWith = subscriptionId}) =>
        platform.queueEvent(endpoint: endpoint, subscriptionId: stampedWith, event: event);

    List<int> batchSizes(String endpoint) =>
        [for (final request in backend.eventRequests(endpoint)) (request.body['events'] as List).length];

    test('sends a batch under the base URL with the application and subscription', () async {
      await queue('notifications', notificationEvent('received'));

      await service.sendQueued(() async => subscriptionId);

      final request = backend.eventRequests('notifications').single;
      expect(request.url.toString(), 'https://notifications.example.com/push/sdk/v1/events/notifications/');
      expect(request.body, {
        'application_id': applicationId,
        'subscription_id': subscriptionId,
        'events': [notificationEvent('received')],
      });
      expect(platform.queuedEvents, isEmpty);
    });

    test('sends at most 100 events per request', () async {
      for (var index = 0; index < 250; index++) {
        await queue('devices', deviceEvent('app_opened'));
      }

      await service.sendQueued(() async => subscriptionId);

      expect(batchSizes('devices'), [100, 100, 50]);
      expect(platform.queuedEvents, isEmpty);
    });

    test('sends each endpoint its own events, notifications first', () async {
      await queue('devices', deviceEvent('app_opened'));
      await queue('notifications', notificationEvent('opened'));

      await service.sendQueued(() async => subscriptionId);

      expect(backend.requests.map((request) => request.path), [
        '/push/sdk/v1/events/notifications/',
        '/push/sdk/v1/events/devices/',
      ]);
    });

    test('sends nothing and keeps the events while there is no subscription', () async {
      await queue('devices', deviceEvent('permission_denied'), stampedWith: null);

      await service.sendQueued(() async => null);

      expect(backend.requests, isEmpty);
      expect(platform.queuedEvents, hasLength(1));
    });

    test('sends events queued without a subscription under the current one', () async {
      await queue('devices', deviceEvent('permission_denied'), stampedWith: null);

      await service.sendQueued(() async => subscriptionId);

      expect(backend.eventRequests('devices').single.body['subscription_id'], subscriptionId);
      expect(platform.queuedEvents, isEmpty);
    });

    test("removes another subscription's events without sending them", () async {
      await queue('notifications', notificationEvent('received'), stampedWith: 'replaced-subscription');
      await queue('notifications', notificationEvent('opened'));

      await service.sendQueued(() async => subscriptionId);

      expect(backend.eventRequests('notifications').single.body['events'], [notificationEvent('opened')]);
      expect(platform.queuedEvents, isEmpty);
    });

    test('reads the stored subscription after taking the snapshot', () async {
      // The subscription changes between the two reads, and native code has
      // already queued an event under the new one.
      final storedIds = ['old-subscription', 'new-subscription'].iterator;
      await queue('notifications', notificationEvent('received'), stampedWith: 'new-subscription');

      await service.sendQueued(() async => (storedIds..moveNext()).current);

      expect(backend.eventRequests('notifications').single.body['subscription_id'], 'new-subscription');
      expect(platform.queuedEvents, isEmpty);
    });

    test('drops a batch the backend refuses with a 400', () async {
      backend.unknownSubscriptionIds.add(subscriptionId);
      await queue('devices', deviceEvent('app_opened'));

      await service.sendQueued(() async => subscriptionId);

      expect(backend.eventRequests('devices'), hasLength(1));
      expect(platform.queuedEvents, isEmpty);
    });

    test('keeps the batch when the backend cannot be reached, and throws', () async {
      backend.answer('POST', '/events/devices/', FakeBackend.networkError);
      await queue('devices', deviceEvent('app_opened'));

      await expectLater(
        service.sendQueued(() async => subscriptionId),
        throwsA(isA<NotificationBackendException>().having((error) => error.statusCode, 'statusCode', isNull)),
      );

      expect(platform.queuedEvents, hasLength(1));
    });

    test('keeps the batch on a 5xx', () async {
      backend.answer('POST', '/events/devices/', () => FakeBackend.html(500));
      await queue('devices', deviceEvent('app_opened'));

      await expectLater(service.sendQueued(() async => subscriptionId), throwsA(isA<NotificationBackendException>()));

      expect(platform.queuedEvents, hasLength(1));
    });

    test("stops an endpoint at a kept batch but still sends the other's", () async {
      backend.answer('POST', '/events/notifications/', () => FakeBackend.html(500));
      for (var index = 0; index < 150; index++) {
        await queue('notifications', notificationEvent('received'));
      }
      await queue('devices', deviceEvent('app_opened'));

      await expectLater(service.sendQueued(() async => subscriptionId), throwsA(isA<NotificationBackendException>()));

      expect(batchSizes('notifications'), [100]);
      expect(batchSizes('devices'), [1]);
      expect(platform.queuedEvents.map((event) => event.endpoint), everyElement('notifications'));
      expect(platform.queuedEvents, hasLength(150));
    });

    test('keeps every event on a 429, and sends nothing more while the wait lasts', () async {
      backend.answer('POST', '/events/notifications/', () => FakeBackend.rateLimited(30), times: 1);
      for (var index = 0; index < 150; index++) {
        await queue('notifications', notificationEvent('received'));
      }
      await queue('devices', deviceEvent('app_opened'));

      await expectLater(
        service.sendQueued(() async => subscriptionId),
        throwsA(isA<NotificationBackendException>()
            .having((error) => error.retryAfter, 'retryAfter', const Duration(seconds: 30))),
      );

      expect(batchSizes('notifications'), [100]);
      expect(backend.eventRequests('devices'), isEmpty);
      expect(platform.queuedEvents, hasLength(151));
    });

    test('retries a 503 before keeping the batch', () async {
      backend.answer('POST', '/events/devices/', () => FakeBackend.html(503), times: 1);
      await queue('devices', deviceEvent('app_opened'));

      await service.sendQueued(() async => subscriptionId);

      expect(backend.eventRequests('devices'), hasLength(2));
      expect(platform.queuedEvents, isEmpty);
    });
  });

  group('FakeBackend events endpoints', () {
    late FakeBackend backend;

    setUp(() => backend = FakeBackend());

    Future<int> post(String endpoint, Map<String, Object?> body) async {
      try {
        await backend.backendClient().send('POST', baseUrl.resolve('sdk/v1/events/$endpoint/'), body, idempotent: true);
        return 204;
      } on NotificationBackendException catch (error) {
        return error.statusCode!;
      }
    }

    Map<String, Object?> batch(List<Map<String, Object?>> events) =>
        {'application_id': applicationId, 'subscription_id': subscriptionId, 'events': events};

    test('answers 400 for an empty batch or one over 100, like the backend', () async {
      expect(await post('devices', batch([])), 400);
      expect(await post('devices', batch(List.filled(101, deviceEvent('app_opened')))), 400);
      expect(await post('devices', batch(List.filled(100, deviceEvent('app_opened')))), 204);
    });

    test('answers 400 for a notification event without a notification id', () async {
      expect(await post('notifications', batch([deviceEvent('received')])), 400);
    });
  });
}
