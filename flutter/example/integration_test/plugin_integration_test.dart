// Runs the plugin against the real native SDK on a device or simulator:
// `flutter test integration_test` from the example. The service at
// BACKEND_URL may or may not be running; nothing here depends on it.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:plingbuddy/plingbuddy.dart';
import 'package:plingbuddy_example/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // askForPermission isn't covered here: it shows the system prompt, which a test can't answer.

  testWidgets('the native SDK answers through the plugin', (WidgetTester tester) async {
    final plingBuddy = PlingBuddy();
    await plingBuddy.initialize(const Configuration(applicationId: applicationId, baseUrl: backendUrl));

    final status = await plingBuddy.permissionStatus();
    // Two token requests at once share one platform request and give the same answer;
    // null until the user grants permission (and, on Android, until Firebase is configured).
    final tokens = await Future.wait([plingBuddy.pushToken(), plingBuddy.pushToken()]).timeout(const Duration(seconds: 20));

    expect(PermissionStatus.values, contains(status));
    expect(tokens.first, tokens.last);
    plingBuddy.dispose();
  });

  testWidgets('a command the native SDK doesn\'t know is refused', (WidgetTester tester) async {
    const channel = MethodChannel('plingbuddy');

    await expectLater(
      channel.invokeMethod<String>('getPlatformVersion', '{}'),
      throwsA(isA<PlatformException>().having((error) => error.code, 'code', 'not_implemented')),
    );
  });
}
