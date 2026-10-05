import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:notification_backend/common.dart';

void main() {
  group('getUUIDFromResponse', () {
    test('returns the uuid from the body', () {
      final response = http.Response('{"uuid": "abc-123"}', 201);
      expect(getUUIDFromResponse(response), 'abc-123');
    });

    test('returns null when the body has no uuid', () {
      final response = http.Response('{"detail": "created"}', 201);
      expect(getUUIDFromResponse(response), isNull);
    });

    test('decodes the body as UTF-8', () {
      final response = http.Response.bytes(utf8.encode('{"uuid": "æøå"}'), 201);
      expect(getUUIDFromResponse(response), 'æøå');
    });
  });
}
