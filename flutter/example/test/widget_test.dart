import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plingbuddy_example/main.dart';

// The example's screen against a fake native SDK at the plugin's channel.

const _commands = MethodChannel('plingbuddy');
const _events = EventChannel('plingbuddy/events');

void main() {
  late List<String> commands;
  late bool granted;

  setUp(() {
    commands = [];
    granted = false;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_commands, (call) async {
      commands.add(call.method);
      return switch (call.method) {
        'askForPermission' => jsonEncode(granted = true),
        'pushToken' => jsonEncode(granted ? 'token-1' : null),
        _ => 'null',
      };
    });
    messenger.setMockStreamHandler(_events, MockStreamHandler.inline(onListen: (_, _) {}));
  });

  testWidgets('starts the SDK, then asks for permission and shows the token', (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    expect(commands.first, 'initialize');
    expect(find.textContaining('Token:'), findsNothing);

    await tester.tap(find.text('Ask for permission'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Token: token-1'), findsOneWidget);
  });

  testWidgets('signs a user in and out', (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'user-1');
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Signed in as user-1'), findsOneWidget);

    await tester.tap(find.text('Log out'));
    await tester.pumpAndSettle();
    expect(find.text('No user signed in this session.'), findsOneWidget);

    expect(commands.where((command) => command == 'login' || command == 'logout'), ['login', 'logout']);
  });
}
