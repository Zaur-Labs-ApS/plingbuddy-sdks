// This is a basic Flutter integration test.
//
// Since integration tests run in a full Flutter application, they can interact
// with the host side of a plugin implementation, unlike Dart unit tests.
//
// For more information about Flutter integration tests, please see
// https://flutter.dev/to/integration-testing

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:notification_backend/notification_backend_platform_interface.dart';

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

  testWidgets('unknown methods are not implemented', (WidgetTester tester) async {
    const channel = MethodChannel('notification_backend');

    await expectLater(
      channel.invokeMethod<void>('getPlatformVersion'),
      throwsA(isA<MissingPluginException>()),
    );
  });
}
