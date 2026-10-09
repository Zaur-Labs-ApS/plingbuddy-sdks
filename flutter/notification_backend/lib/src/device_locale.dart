import 'package:notification_backend/notification_backend_platform_interface.dart';

final _countryCode = RegExp(r'^[A-Za-z]{2}$');

/// The backend's `max_length` for a recipient's time zone.
const _maxTimezoneLength = 64;

/// Returns the values from [reported] the backend accepts, with the rest
/// left out, so a detected value can never make a recipient write fail.
///
/// The country is kept only as a two-letter code, upper-cased (iOS can report
/// an area such as `419` or `001`), and the language and time zone only when
/// they aren't blank. The language tag is otherwise sent as reported: the
/// backend reduces `pt-BR` to `pt` and ignores a language it doesn't know.
LocaleAndTimezone usableLocaleAndTimezone(LocaleAndTimezone reported) {
  final country = reported.country?.trim();
  final language = reported.language?.trim();
  final timezone = reported.timezone?.trim();
  return LocaleAndTimezone(
    country: country != null && _countryCode.hasMatch(country) ? country.toUpperCase() : null,
    language: language == null || language.isEmpty ? null : language,
    timezone: timezone == null || timezone.isEmpty || timezone.length > _maxTimezoneLength ? null : timezone,
  );
}
