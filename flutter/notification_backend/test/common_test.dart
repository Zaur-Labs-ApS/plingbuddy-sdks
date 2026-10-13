import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:notification_backend/src/common.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';

import 'helpers/fake_backend.dart';

Matcher throwsBackendException({int? statusCode, Map<String, Object?> errors = const {}}) {
  return throwsA(isA<NotificationBackendException>()
      .having((exception) => exception.statusCode, 'statusCode', statusCode)
      .having((exception) => exception.errors, 'errors', errors));
}

void main() {
  group('normalizedBaseUrl', () {
    test('adds a trailing slash so a path prefix survives resolving', () {
      final url = normalizedBaseUrl('https://example.com/push');

      expect(url.toString(), 'https://example.com/push/');
      expect(url.resolve('sdk/v1/subscriptions/register/').path, '/push/sdk/v1/subscriptions/register/');
    });

    test('keeps a URL that already ends with a slash', () {
      expect(normalizedBaseUrl('https://example.com/push/').toString(), 'https://example.com/push/');
      expect(normalizedBaseUrl('http://localhost:8000').toString(), 'http://localhost:8000/');
    });
  });

  group('checkedResponse', () {
    for (final status in [200, 201, 204]) {
      test('accepts $status', () async {
        final response = http.Response('', status);
        expect(await checkedResponse(Future.value(response)), same(response));
      });
    }

    test('throws with the keyed error body on 400', () {
      final response = FakeBackend.json(400, {'recipient_id': ['Recipient not found.']});

      expect(
        checkedResponse(Future.value(response)),
        throwsBackendException(statusCode: 400, errors: {'recipient_id': ['Recipient not found.']}),
      );
    });

    test('throws on 404 and 5xx', () {
      expect(checkedResponse(Future.value(FakeBackend.json(404, {'detail': 'Not found.'}))),
          throwsBackendException(statusCode: 404, errors: {'detail': 'Not found.'}));
      expect(checkedResponse(Future.value(http.Response('', 500))), throwsBackendException(statusCode: 500));
    });

    test('throws without errors when the body is not a JSON object', () {
      expect(checkedResponse(Future.value(FakeBackend.html(502))), throwsBackendException(statusCode: 502));
      expect(checkedResponse(Future.value(http.Response('["error"]', 400))), throwsBackendException(statusCode: 400));
    });

    test('throws a rate-limited exception with the wait the backend asked for on 429', () {
      expect(
        checkedResponse(Future.value(FakeBackend.rateLimited(42))),
        throwsA(isA<NotificationBackendException>()
            .having((exception) => exception.isRateLimited, 'isRateLimited', isTrue)
            .having((exception) => exception.retryAfter, 'retryAfter', const Duration(seconds: 42))
            .having((exception) => exception.errors, 'errors', {'detail': 'Request was throttled.'})),
      );
    });

    test('has no retryAfter for other refusals', () {
      expect(
        checkedResponse(Future.value(http.Response('', 503, headers: {'retry-after': '10'}))),
        throwsA(isA<NotificationBackendException>()
            .having((exception) => exception.isRateLimited, 'isRateLimited', isFalse)
            .having((exception) => exception.retryAfter, 'retryAfter', isNull)),
      );
    });

    test('wraps network errors without a status code', () {
      final request = Future<http.Response>.error(http.ClientException('Connection refused'));

      expect(
        checkedResponse(request),
        throwsA(isA<NotificationBackendException>()
            .having((exception) => exception.statusCode, 'statusCode', isNull)
            .having((exception) => exception.cause, 'cause', isA<http.ClientException>())),
      );
    });
  });

  group('retryAfterFrom', () {
    Duration retryAfter(String? header) =>
        retryAfterFrom(http.Response('', 429, headers: {'retry-after': ?header}));

    test('reads whole seconds', () {
      expect(retryAfter('30'), const Duration(seconds: 30));
      expect(retryAfter(' 7 '), const Duration(seconds: 7));
    });

    test('falls back to a minute when the header is missing or unreadable', () {
      for (final header in [null, '', 'soon', '-5', '1.5', 'Wed, 21 Oct 2026 07:28:00 GMT']) {
        expect(retryAfter(header), const Duration(minutes: 1), reason: '$header');
      }
    });

    test('waits at least a second and at most an hour', () {
      expect(retryAfter('0'), const Duration(seconds: 1));
      expect(retryAfter('86400'), const Duration(hours: 1));
      expect(retryAfter('99999999999999999999'), const Duration(minutes: 1));
      expect(retryAfter('9223372036854775807'), const Duration(hours: 1));
    });
  });

  group('uuidFromResponse', () {
    test('returns the uuid from a 201 or 200 body', () {
      expect(uuidFromResponse(http.Response('{"uuid": "abc-123"}', 201)), 'abc-123');
      expect(uuidFromResponse(http.Response('{"uuid": "abc-123"}', 200)), 'abc-123');
    });

    test('decodes the body as UTF-8', () {
      final response = http.Response.bytes(utf8.encode('{"uuid": "æøå"}'), 201);
      expect(uuidFromResponse(response), 'æøå');
    });

    test('throws on other statuses', () {
      expect(() => uuidFromResponse(http.Response('', 204)), throwsBackendException(statusCode: 204));
    });

    test('throws when the body has no usable uuid', () {
      for (final body in ['{"detail": "created"}', '{"uuid": 42}', '["abc"]', '<html></html>', '']) {
        expect(() => uuidFromResponse(http.Response(body, 201)), throwsBackendException(statusCode: 201),
            reason: body);
      }
    });
  });

  group('NotificationBackendException', () {
    test('tells which field the backend refused', () {
      const exception = NotificationBackendException(
        'refused',
        statusCode: 400,
        errors: {'provider_token': 'Provider token is invalid.'},
      );

      expect(exception.hasErrorFor('provider_token'), isTrue);
      expect(exception.hasErrorFor('recipient_id'), isFalse);
      expect(exception.isNotFound, isFalse);
    });

    test('exposes the error code', () {
      const exception = NotificationBackendException(
        'refused',
        statusCode: 400,
        errors: {'error': 'In use', 'error_code': 'does_already_exist'},
      );

      expect(exception.errorCode, 'does_already_exist');
      expect(const NotificationBackendException('refused').errorCode, isNull);
    });

    test('recognizes not found', () {
      expect(const NotificationBackendException('missing', statusCode: 404).isNotFound, isTrue);
    });

    test('recognizes rate limiting and says how long to wait', () {
      const exception = NotificationBackendException('slow down', statusCode: 429, retryAfter: Duration(seconds: 30));

      expect(exception.isRateLimited, isTrue);
      expect(const NotificationBackendException('refused', statusCode: 400).isRateLimited, isFalse);
      expect(exception.toString(), contains('retry after 30 s'));
    });
  });
}
