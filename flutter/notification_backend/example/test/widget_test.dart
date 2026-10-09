import 'dart:convert';

import 'package:flutter/material.dart';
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
  Future<LocaleAndTimezone> getLocaleAndTimezone() async =>
      const LocaleAndTimezone(language: 'en-DK', country: 'DK', timezone: 'Europe/Copenhagen');

  @override
  Future<String?> getApnsEnvironment() async => 'development';

  @override
  Future<void> shareState({required String applicationId, required String baseUrl, String? subscriptionId}) async {}

  @override
  Future<String> queueEvent({required String endpoint, String? subscriptionId, required Map<String, Object?> event}) async =>
      'event';

  @override
  Future<List<QueuedEvent>> pendingEvents() async => const [];

  @override
  Future<void> removeEvents(List<String> names) async {}

  @override
  Future<void> setShowInForeground(bool? show) async {}

  @override
  Future<NotificationPermission> getPermissionStatus() async => NotificationPermission.notDetermined;

  @override
  Future<int> reportDeliveredNotifications({String? subscriptionId}) async => 0;
}

void main() {
  late FakeNotificationBackendPlatform platform;
  late List<http.Request> requests;
  late int failuresLeft;
  late http.Client backend;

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
    requests = [];
    failuresLeft = 0;
    backend = MockClient((request) async {
      requests.add(request);
      if (failuresLeft > 0) {
        failuresLeft--;
        return http.Response(jsonEncode({'detail': 'Server error'}), 500);
      }
      return http.Response(jsonEncode({'uuid': 'uuid-${requests.length}'}), 201);
    });
  });

  Future<void> startApp(WidgetTester tester) => http.runWithClient(() async {
        await tester.pumpWidget(const MyApp());
        await tester.pumpAndSettle();
      }, () => backend);

  Finder button(String label) =>
      find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton));

  bool isEnabled(WidgetTester tester, String label) =>
      tester.widget<ButtonStyleButton>(button(label)).onPressed != null;

  List<Map<String, Object?>> recipientRegistrations() => [
        for (final request in requests)
          if (request.method == 'POST' && request.url.path.endsWith('/recipients/register/'))
            Map<String, Object?>.from(jsonDecode(request.body) as Map),
      ];

  List<Map<String, Object?>> recipientUpdates() => [
        for (final request in requests)
          if (request.method == 'PUT' && request.url.path.contains('/recipients/'))
            Map<String, Object?>.from(jsonDecode(request.body) as Map),
      ];

  testWidgets('asks for permission and shows the token', (WidgetTester tester) async {
    await startApp(tester);

    expect(find.textContaining("hasn't given permissions"), findsOneWidget);

    await http.runWithClient(() async {
      await tester.tap(button('Ask for permission'));
      await tester.pumpAndSettle();
    }, () => backend);

    expect(find.textContaining('Token: device-token'), findsOneWidget);
    expect(button('Ask for permission'), findsNothing);
  });

  testWidgets('shows the token right away when already granted', (WidgetTester tester) async {
    platform.token = 'device-token';

    await startApp(tester);

    expect(find.textContaining('Token: device-token'), findsOneWidget);
    expect(button('Ask for permission'), findsNothing);
  });

  testWidgets('keeps the buttons disabled until connected', (WidgetTester tester) async {
    await http.runWithClient(() => tester.pumpWidget(const MyApp()), () => backend);

    expect(find.textContaining('Connecting to'), findsOneWidget);
    expect(isEnabled(tester, 'Ask for permission'), isFalse);
    expect(isEnabled(tester, 'Sign in'), isFalse);

    await http.runWithClient(() => tester.pumpAndSettle(), () => backend);

    expect(find.textContaining('Connected to'), findsOneWidget);
    expect(isEnabled(tester, 'Ask for permission'), isTrue);
  });

  testWidgets('shows a failed connection and connects on retry', (WidgetTester tester) async {
    failuresLeft = 1;

    await startApp(tester);

    expect(find.text('Not connected'), findsOneWidget);
    expect(find.textContaining('HTTP 500'), findsOneWidget);
    expect(isEnabled(tester, 'Ask for permission'), isFalse);

    await http.runWithClient(() async {
      await tester.tap(button('Retry'));
      await tester.pumpAndSettle();
    }, () => backend);

    expect(find.textContaining('Connected to'), findsOneWidget);
    expect(button('Retry'), findsNothing);
    expect(isEnabled(tester, 'Ask for permission'), isTrue);
  });

  testWidgets('starts without an external id, signs in and logs out', (WidgetTester tester) async {
    await startApp(tester);
    expect(recipientRegistrations().single, isNot(contains('external_id')));

    await http.runWithClient(() async {
      await tester.enterText(find.byType(TextField), 'user-1');
      await tester.tap(button('Sign in'));
      await tester.pumpAndSettle();
    }, () => backend);

    expect(find.text('Signed in as user-1'), findsOneWidget);
    expect(recipientRegistrations(), hasLength(1));
    expect(recipientUpdates().last['external_id'], 'user-1');

    await http.runWithClient(() async {
      await tester.tap(button('Log out'));
      await tester.pumpAndSettle();
    }, () => backend);

    expect(find.text('No user signed in this session.'), findsOneWidget);
    expect(recipientRegistrations(), hasLength(2));
    expect(recipientRegistrations().last, isNot(contains('external_id')));
  });

  testWidgets('shows a failed sign-in as unfinished until it is retried or logged out', (WidgetTester tester) async {
    Future<void> tap(String label) => http.runWithClient(() async {
          await tester.tap(button(label));
          await tester.pumpAndSettle();
        }, () => backend);

    await startApp(tester);
    await tester.enterText(find.byType(TextField), 'user-1');
    failuresLeft = 1;
    await tap('Sign in');

    expect(find.textContaining("Signing in as user-1 didn't finish"), findsOneWidget);
    expect(find.textContaining('Signed in as'), findsNothing);
    expect(find.text('No user signed in this session.'), findsNothing);

    await tap('Retry sign-in');

    expect(find.text('Signed in as user-1'), findsOneWidget);
    expect(button('Retry sign-in'), findsNothing);
    expect(recipientUpdates().last['external_id'], 'user-1');

    await tester.enterText(find.byType(TextField), 'user-2');
    failuresLeft = 1;
    await tap('Sign in');
    expect(find.textContaining("Signing in as user-2 didn't finish"), findsOneWidget);

    await tap('Log out');

    expect(find.textContaining("didn't finish"), findsNothing);
    expect(find.text('No user signed in this session.'), findsOneWidget);
  });

  testWidgets('shows a failed logout as unfinished until it is retried', (WidgetTester tester) async {
    Future<void> tap(String label) => http.runWithClient(() async {
          await tester.tap(button(label));
          await tester.pumpAndSettle();
        }, () => backend);

    await startApp(tester);
    await tester.enterText(find.byType(TextField), 'user-1');
    await tap('Sign in');
    failuresLeft = 1;
    await tap('Log out');

    expect(find.textContaining("Logging out didn't finish"), findsOneWidget);
    expect(find.textContaining('Signed in as'), findsNothing);
    expect(find.text('No user signed in this session.'), findsNothing);

    await tap('Ask for permission');

    expect(find.textContaining("didn't finish"), findsNothing);
    expect(find.text('No user signed in this session.'), findsOneWidget);
    expect(recipientRegistrations().last, isNot(contains('external_id')));
  });

  testWidgets('shows the user signed in once asking for permission finished the sign-in', (WidgetTester tester) async {
    await startApp(tester);
    await tester.enterText(find.byType(TextField), 'user-1');
    failuresLeft = 1;
    await http.runWithClient(() async {
      await tester.tap(button('Sign in'));
      await tester.pumpAndSettle();
      await tester.tap(button('Ask for permission'));
      await tester.pumpAndSettle();
    }, () => backend);

    expect(find.text('Signed in as user-1'), findsOneWidget);
    expect(recipientUpdates().last['external_id'], 'user-1');
  });
}
