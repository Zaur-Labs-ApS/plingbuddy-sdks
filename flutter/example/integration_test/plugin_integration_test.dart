// This is a basic Flutter integration test.
//
// Since integration tests run in a full Flutter application, they can interact
// with the host side of a plugin implementation, unlike Dart unit tests.
//
// For more information about Flutter integration tests, please see
// https://flutter.dev/to/integration-testing

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend_example/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // askForPermission isn't covered here: it shows the system prompt, which a test can't answer.

  testWidgets('getToken is handled by the native plugin', (WidgetTester tester) async {
    // Throws MissingPluginException if the native side isn't registered.
    final token = await NotificationBackendPlatform.instance.getToken().timeout(const Duration(seconds: 20));

    // Null until the user grants permission (and, on Android, until Firebase is configured).
    if (token != null) {
      expect(token, isNotEmpty);
    }
  });

  testWidgets('getToken never prompts', (WidgetTester tester) async {
    // Two calls in a row must both complete; a prompt would leave them waiting.
    final tokens = await Future.wait([
      NotificationBackendPlatform.instance.getToken(),
      NotificationBackendPlatform.instance.getToken(),
    ]).timeout(const Duration(seconds: 20));

    expect(tokens.first, tokens.last);
  });

  testWidgets('getOperatingSystemVersion returns a short version', (WidgetTester tester) async {
    final version = await NotificationBackendPlatform.instance.getOperatingSystemVersion();

    expect(version, isNotNull);
    expect(version, isNotEmpty);
    expect(version!.length, lessThanOrEqualTo(50));
  });

  testWidgets('getLocaleAndTimezone returns an IANA time zone name and a language', (WidgetTester tester) async {
    final values = await NotificationBackendPlatform.instance.getLocaleAndTimezone();

    // An IANA name such as Europe/Copenhagen, or UTC/GMT on a bare simulator, not an abbreviation such as CEST.
    expect(values.timezone, matches(r'^([A-Za-z_]+(/[A-Za-z0-9_+-]+)+|UTC|GMT)$'));
    expect(values.language, isNotEmpty);
  });

  testWidgets('getApnsEnvironment names an APNs environment on iOS', (WidgetTester tester) async {
    final environment = await NotificationBackendPlatform.instance.getApnsEnvironment();

    expect(environment, anyOf('development', 'production'));
  }, skip: defaultTargetPlatform != TargetPlatform.iOS);

  testWidgets('the example app connects or says why not', (WidgetTester tester) async {
    // Whether a backend runs at BACKEND_URL is up to whoever runs this, so
    // either outcome passes; the app must just not hang or crash.
    await tester.pumpWidget(const MyApp());

    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (find.textContaining('Connecting to').evaluate().isNotEmpty && DateTime.now().isBefore(deadline)) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    expect(
      find.textContaining('Connected to').evaluate().isNotEmpty || find.text('Not connected').evaluate().isNotEmpty,
      isTrue,
    );
  });

  testWidgets('unknown methods are not implemented', (WidgetTester tester) async {
    const channel = MethodChannel('notification_backend');

    await expectLater(
      channel.invokeMethod<void>('getPlatformVersion'),
      throwsA(isA<MissingPluginException>()),
    );
  });
}
