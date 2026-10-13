import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:notification_backend/src/backend_client.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';

import 'helpers/fake_backend.dart';

class _TrackingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => throw UnimplementedError();

  @override
  void close() => closed = true;
}

void main() {
  final url = Uri.parse('https://notifications.example.com/sdk/v1/subscriptions/register/');
  late FakeBackend backend;
  late BackendClient client;

  setUp(() {
    backend = FakeBackend();
    client = backend.backendClient(timeout: const Duration(milliseconds: 20));
  });

  Future<http.Response> send({required bool idempotent}) =>
      client.send('POST', url, {'provider_token': 'device-token'}, idempotent: idempotent);

  final transientFailures = <String, FutureOr<http.Response> Function()>{
    'a network error': FakeBackend.networkError,
    'a timeout': FakeBackend.noAnswer,
    '502': () => FakeBackend.json(502, {}),
    '503': () => FakeBackend.json(503, {}),
    '504': () => FakeBackend.json(504, {}),
  };

  test('sends the payload as JSON', () async {
    final response = await send(idempotent: true);

    expect(response.statusCode, 201);
    expect(backend.requests.single.body, {'provider_token': 'device-token'});
    expect(backend.requests.single.headers['content-type'], startsWith('application/json'));
  });

  group('idempotent requests', () {
    transientFailures.forEach((name, failure) {
      test('are retried after $name', () async {
        backend.answer('POST', '/register/', failure, times: 1);

        expect((await send(idempotent: true)).statusCode, 201);
        expect(backend.requests, hasLength(2));
      });
    });

    test('give up after the configured retries', () async {
      backend.answer('POST', '/register/', () => FakeBackend.json(503, {}));

      await expectLater(
        send(idempotent: true),
        throwsA(isA<NotificationBackendException>().having((error) => error.statusCode, 'statusCode', 503)),
      );
      expect(backend.requests, hasLength(1 + instantRetryDelays.length));
    });

    for (final status in [400, 404, 500]) {
      test('are not retried after $status', () async {
        backend.answer('POST', '/register/', () => FakeBackend.json(status, {}));

        await expectLater(send(idempotent: true), throwsA(isA<NotificationBackendException>()));
        expect(backend.requests, hasLength(1));
      });
    }
  });

  group('non-idempotent requests', () {
    for (final name in ['a network error', 'a timeout', '502', '504']) {
      test('are not retried after $name, which the backend may have handled', () async {
        backend.answer('POST', '/register/', transientFailures[name]!);

        await expectLater(send(idempotent: false), throwsA(isA<NotificationBackendException>()));
        expect(backend.requests, hasLength(1));
      });
    }

    test('are retried after 503, which the backend did not handle', () async {
      backend.answer('POST', '/register/', () => FakeBackend.json(503, {}), times: 1);

      expect((await send(idempotent: false)).statusCode, 201);
      expect(backend.requests, hasLength(2));
    });
  });

  group('rate limiting', () {
    final eventsUrl = Uri.parse('https://notifications.example.com/sdk/v1/events/devices/');
    final isRateLimited = isA<NotificationBackendException>()
        .having((error) => error.isRateLimited, 'isRateLimited', isTrue);

    Future<http.Response> sendEvents() =>
        client.send(
          'POST',
          eventsUrl,
          {'subscription_id': 'subscription-uuid', 'events': [deviceEvent('app_opened')]},
          idempotent: true,
          budget: RequestBudget.events,
        );

    for (final idempotent in [true, false]) {
      test('a 429 is not retried, and carries the wait (idempotent: $idempotent)', () async {
        backend.answer('POST', '/register/', () => FakeBackend.rateLimited(30));

        await expectLater(
          send(idempotent: idempotent),
          throwsA(isRateLimited.having((error) => error.retryAfter, 'retryAfter', const Duration(seconds: 30))),
        );
        expect(backend.requests, hasLength(1));
      });
    }

    test('a 429 on a retry stops the retries', () async {
      backend.answer('POST', '/register/', () => FakeBackend.rateLimited(30));
      backend.answer('POST', '/register/', () => FakeBackend.json(503, {}), times: 1);

      await expectLater(send(idempotent: true), throwsA(isRateLimited));
      expect(backend.requests, hasLength(2));
    });

    test('pauses the budget: later requests fail without being sent', () async {
      backend.answer('POST', '/register/', () => FakeBackend.rateLimited(30), times: 1);
      await expectLater(send(idempotent: true), throwsA(isRateLimited));

      await expectLater(
        send(idempotent: false),
        throwsA(isRateLimited.having(
          (error) => error.retryAfter,
          'retryAfter',
          allOf(greaterThan(const Duration(seconds: 29)), lessThanOrEqualTo(const Duration(seconds: 30))),
        )),
      );
      expect(backend.requests, hasLength(1));
    });

    test('a paused request asks to wait at least a second, even when the pause is about to end', () async {
      backend.answer('POST', '/register/', () => FakeBackend.rateLimited(1), times: 1);
      await expectLater(send(idempotent: true), throwsA(isRateLimited));

      await expectLater(
        send(idempotent: true),
        throwsA(isRateLimited.having((error) => error.retryAfter, 'retryAfter', const Duration(seconds: 1))),
      );
    });

    test('leaves the other budget alone', () async {
      backend.answer('POST', '/register/', () => FakeBackend.rateLimited(30), times: 1);
      await expectLater(send(idempotent: true), throwsA(isRateLimited));

      expect((await sendEvents()).statusCode, 204);

      backend.answer('POST', '/events/devices/', () => FakeBackend.rateLimited(30), times: 1);
      await expectLater(sendEvents(), throwsA(isRateLimited));
      await expectLater(sendEvents(), throwsA(isRateLimited));
      expect(backend.requestsTo('POST', '/events/devices/'), hasLength(2));
    });

    test('sends again once the wait has passed', () {
      fakeAsync((async) {
        backend.answer('POST', '/register/', () => FakeBackend.rateLimited(30), times: 1);
        send(idempotent: true).ignore();
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 29));
        Object? failure;
        send(idempotent: true).catchError((Object error) {
          failure = error;
          return http.Response('', 500);
        });
        async.flushMicrotasks();
        expect(failure, isRateLimited);
        expect(backend.requests, hasLength(1));

        async.elapse(const Duration(seconds: 1));
        http.Response? response;
        send(idempotent: true).then((answer) => response = answer);
        async.flushMicrotasks();
        expect(response?.statusCode, 201);
        expect(backend.requests, hasLength(2));
      });
    });

    test('a shorter wait does not cut a longer one short', () {
      fakeAsync((async) {
        backend.answer('POST', '/register/', () => FakeBackend.rateLimited(60), times: 1);
        backend.answer('PUT', '/update_info/', () => FakeBackend.rateLimited(5), times: 1);
        send(idempotent: true).ignore();
        // Sent before the first answer arrived, so it isn't paused yet.
        client.send('PUT', url.resolve('../uuid/update_info/'), {}, idempotent: true).ignore();
        async.flushMicrotasks();
        expect(backend.requests, hasLength(2));

        async.elapse(const Duration(seconds: 10));
        send(idempotent: true).ignore();
        async.flushMicrotasks();
        expect(backend.requests, hasLength(2));
      });
    });

    test('close ends the pause timers', () {
      fakeAsync((async) {
        backend.answer('POST', '/register/', () => FakeBackend.rateLimited(30), times: 1);
        send(idempotent: true).ignore();
        async.flushMicrotasks();
        expect(async.pendingTimers, isNotEmpty);

        client.close();
        expect(async.pendingTimers, isEmpty);
      });
    });
  });

  test('reports a timeout without a status code', () async {
    backend.answer('POST', '/register/', FakeBackend.noAnswer);

    await expectLater(
      send(idempotent: false),
      throwsA(isA<NotificationBackendException>()
          .having((error) => error.statusCode, 'statusCode', isNull)
          .having((error) => error.cause, 'cause', isA<TimeoutException>())),
    );
  });

  test('waits the configured delay before retrying', () async {
    client = BackendClient(httpClient: backend.client, retryDelays: const [Duration(milliseconds: 50)]);
    backend.answer('POST', '/register/', () => FakeBackend.json(503, {}), times: 1);
    final stopwatch = Stopwatch()..start();

    await send(idempotent: true);

    expect(stopwatch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 50)));
  });

  test('closes only an HTTP client it created', () {
    final injected = _TrackingClient();
    BackendClient(httpClient: injected).close();
    expect(injected.closed, isFalse);

    final created = _TrackingClient();
    http.runWithClient(() => BackendClient().close(), () => created);
    expect(created.closed, isTrue);
  });
}
