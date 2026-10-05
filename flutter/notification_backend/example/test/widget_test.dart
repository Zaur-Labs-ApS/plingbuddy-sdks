import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'package:notification_backend_example/main.dart';

class FakeNotificationBackendPlatform
    with MockPlatformInterfaceMixin
    implements NotificationBackendPlatform {
  String? token;

  @override
  Future<String?> askForPermission({
    String? settingsTitle,
    String? settingsMessage,
    String? settingsOpenButton,
    String? settingsCancelButton,
  }) async {
    token = 'device-token';
    return token;
  }

  @override
  Future<String?> getToken() async => token;

  @override
  Future<String?> getOperatingSystemVersion() async => '17.5';

  @override
  Future<String?> getApnsEnvironment() async => 'development';
}

void main() {
  late FakeNotificationBackendPlatform platform;
  final backend = MockClient((request) async => http.Response(jsonEncode({'uuid': 'uuid'}), 201));

  setUp(() {
    platform = FakeNotificationBackendPlatform();
    NotificationBackendPlatform.instance = platform;
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    PackageInfo.setMockInitialValues(
      appName: 'Example',
      packageName: 'dk.zaur.notification_backend_example',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  testWidgets('asks for permission and shows the token', (WidgetTester tester) async {
    await http.runWithClient(() async {
      await tester.pumpWidget(const MyApp());
      await tester.pumpAndSettle();

      expect(find.textContaining("hasn't given permissions"), findsOneWidget);

      await tester.tap(find.text('Ask for permission'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Token: device-token'), findsOneWidget);
      expect(find.text('Ask for permission'), findsNothing);
    }, () => backend);
  });

  testWidgets('shows the token right away when already granted', (WidgetTester tester) async {
    platform.token = 'device-token';

    await http.runWithClient(() async {
      await tester.pumpWidget(const MyApp());
      await tester.pumpAndSettle();
    }, () => backend);

    expect(find.textContaining('Token: device-token'), findsOneWidget);
    expect(find.text('Ask for permission'), findsNothing);
  });
}
