import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/src/device_locale.dart';

void main() {
  group('usableLocaleAndTimezone', () {
    test('keeps what the device reports', () {
      final usable = usableLocaleAndTimezone(
        const LocaleAndTimezone(language: 'da-DK', country: 'DK', timezone: 'Europe/Copenhagen'),
      );

      expect(usable.language, 'da-DK');
      expect(usable.country, 'DK');
      expect(usable.timezone, 'Europe/Copenhagen');
    });

    test('upper-cases the country', () {
      expect(usableLocaleAndTimezone(const LocaleAndTimezone(country: 'dk')).country, 'DK');
    });

    test('leaves out a country that is not a two-letter code', () {
      for (final country in ['419', '001', 'DNK', '', ' ']) {
        expect(usableLocaleAndTimezone(LocaleAndTimezone(country: country)).country, isNull, reason: country);
      }
    });

    test('sends the language tag as reported, for the backend to reduce', () {
      for (final language in ['pt-BR', 'zh-Hant-TW', 'nb', 'und']) {
        expect(usableLocaleAndTimezone(LocaleAndTimezone(language: language)).language, language);
      }
    });

    test('leaves out a blank language and time zone', () {
      final usable = usableLocaleAndTimezone(const LocaleAndTimezone(language: ' ', timezone: ''));

      expect(usable.language, isNull);
      expect(usable.timezone, isNull);
    });

    test('leaves out a time zone longer than the backend stores', () {
      expect(usableLocaleAndTimezone(LocaleAndTimezone(timezone: 'A/${'b' * 63}')).timezone, isNull);
      expect(usableLocaleAndTimezone(LocaleAndTimezone(timezone: 'A/${'b' * 62}')).timezone, 'A/${'b' * 62}');
    });

    test('keeps missing values missing', () {
      final usable = usableLocaleAndTimezone(const LocaleAndTimezone());

      expect(usable.language, isNull);
      expect(usable.country, isNull);
      expect(usable.timezone, isNull);
    });
  });
}
