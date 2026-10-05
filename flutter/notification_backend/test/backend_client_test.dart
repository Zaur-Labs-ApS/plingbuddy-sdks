import 'dart:async';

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
