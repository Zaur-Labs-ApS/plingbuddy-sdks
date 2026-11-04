import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plingbuddy/plingbuddy.dart';

// The plugin only translates: each call becomes a bridge command with JSON
// arguments (spec/bridge.md), and each result and event comes back as Dart.
// The native bridge is faked at the channel, the plugin's boundary.

const _commands = MethodChannel('plingbuddy');
const _events = EventChannel('plingbuddy/events');

typedef _Command = ({String command, Map<String, Object?> arguments});

class _FakeBridge {
  final List<_Command> received = [];

  /// The JSON result of each command; null when it isn't in the map.
  Map<String, String> results = {};

  /// Answered as the native error instead of a result, when set.
  PlatformException? failure;

  MockStreamHandlerEventSink? sink;

  void install() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_commands, (call) async {
      received.add((command: call.method, arguments: jsonDecode(call.arguments as String) as Map<String, Object?>));
      if (failure != null) throw failure!;
      return results[call.method];
    });
    messenger.setMockStreamHandler(
      _events,
      MockStreamHandler.inline(
        onListen: (_, events) {
          sink = events;
        },
        onCancel: (_) {
          sink = null;
        },
      ),
    );
  }

  void emit(String name, Map<String, Object?> payload) => sink!.success([name, jsonEncode(payload)]);
}

/// Runs [action] and answers what it reported to [FlutterError.onError].
Future<List<FlutterErrorDetails>> _reported(Future<void> Function() action) async {
  final reported = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = reported.add;
  try {
    await action();
    await pumpEventQueue();
  } finally {
    FlutterError.onError = previous;
  }
  return reported;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeBridge bridge;
  late PlingBuddy plingBuddy;

  setUp(() {
    bridge = _FakeBridge()..install();
    plingBuddy = PlingBuddy();
  });

  tearDown(() async {
    plingBuddy.dispose();
    // Lets the event stream's cancel reach the fake before the next test installs its own.
    await pumpEventQueue();
  });

  group('each call is its bridge command', () {
    final cases =
        <
          ({
            String description,
            Future<Object?> Function(PlingBuddy) call,
            _Command expected,
            String? resultJson,
            Object? answer,
          })
        >[
          (
            description: 'initialize with defaults',
            call: (sdk) => sdk.initialize(const Configuration(applicationId: 'app')),
            expected: (
              command: 'initialize',
              arguments: {
                'applicationId': 'app',
                'baseUrl': PlingBuddy.productionUrl,
                'fetchLocaleAndTimezone': false,
                'hasIdentityTokenProvider': false,
              },
            ),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'initialize with everything',
            call: (sdk) => sdk.initialize(
              Configuration(
                applicationId: 'app',
                baseUrl: PlingBuddy.stagingUrl,
                showNotificationsInForeground: false,
                fetchLocaleAndTimezone: true,
                identityTokenProvider: (_) async => 'token',
              ),
              externalId: 'user-1',
              recipientData: const RecipientData(email: 'a@example.com', country: ''),
              deviceProperties: const {'tier': 'gold'},
            ),
            expected: (
              command: 'initialize',
              arguments: {
                'applicationId': 'app',
                'baseUrl': PlingBuddy.stagingUrl,
                'showNotificationsInForeground': false,
                'fetchLocaleAndTimezone': true,
                'hasIdentityTokenProvider': true,
                'externalId': 'user-1',
                'recipientData': {'email': 'a@example.com', 'country': ''},
                'deviceProperties': {'tier': 'gold'},
              },
            ),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'login',
            call: (sdk) => sdk.login('user-1', identityToken: 'jwt'),
            expected: (command: 'login', arguments: {'externalId': 'user-1', 'identityToken': 'jwt'}),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'logout',
            call: (sdk) => sdk.logout(),
            expected: (command: 'logout', arguments: {}),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'setRecipientData leaves out the fields to keep',
            call: (sdk) => sdk.setRecipientData(
              const RecipientData(
                language: 'da',
                timezone: '',
                metadata: {'plan': 1},
                notificationPreference: NotificationPreference.required,
              ),
            ),
            expected: (
              command: 'setRecipientData',
              arguments: {
                'language': 'da',
                'timezone': '',
                'metadata': {'plan': 1},
                'notificationPreference': 'required',
              },
            ),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'setNotificationPreference',
            call: (sdk) => sdk.setNotificationPreference(NotificationPreference.all),
            expected: (command: 'setNotificationPreference', arguments: {'preference': 'all'}),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'setTags',
            call: (sdk) => sdk.setTags(const {'vip': true, 'level': 3, 'team': 'red'}),
            expected: (
              command: 'setTags',
              arguments: {
                'tags': {'vip': true, 'level': 3, 'team': 'red'},
              },
            ),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'removeTags',
            call: (sdk) => sdk.removeTags(const ['vip']),
            expected: (
              command: 'removeTags',
              arguments: {
                'keys': ['vip'],
              },
            ),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'setDeviceProperties',
            call: (sdk) => sdk.setDeviceProperties(const {'model': 'x'}),
            expected: (
              command: 'setDeviceProperties',
              arguments: {
                'properties': {'model': 'x'},
              },
            ),
            resultJson: 'null',
            answer: null,
          ),
          (
            description: 'askForPermission with the Settings texts',
            call: (sdk) => sdk.askForPermission(
              settingsPrompt: const SettingsPrompt(title: 'Off', cancelButton: 'Later'),
            ),
            expected: (
              command: 'askForPermission',
              arguments: {
                'settingsPrompt': {'title': 'Off', 'cancelButton': 'Later'},
              },
            ),
            resultJson: 'true',
            answer: true,
          ),
          (
            description: 'permissionStatus',
            call: (sdk) => sdk.permissionStatus(),
            expected: (command: 'permissionStatus', arguments: {}),
            resultJson: '"provisional"',
            answer: PermissionStatus.provisional,
          ),
          (
            description: 'pushToken',
            call: (sdk) => sdk.pushToken(),
            expected: (command: 'pushToken', arguments: {}),
            resultJson: '"abc123"',
            answer: 'abc123',
          ),
          (
            description: 'deleteRecipient',
            call: (sdk) => sdk.deleteRecipient(),
            expected: (command: 'deleteRecipient', arguments: {}),
            resultJson: '"pending"',
            answer: DeletionOutcome.pending,
          ),
        ];

    for (final testCase in cases) {
      test(testCase.description, () async {
        bridge.results = {testCase.expected.command: ?testCase.resultJson};

        final answer = await testCase.call(plingBuddy);

        expect(bridge.received.single.command, testCase.expected.command);
        expect(bridge.received.single.arguments, testCase.expected.arguments);
        expect(answer, testCase.answer);
      });
    }
  });

  test('a command the bridge refuses is reported and answers its default', () async {
    bridge.failure = PlatformException(code: 'malformed_arguments', message: 'keys is required');
    late Object? answers;

    final reported = await _reported(() async {
      answers = [
        await plingBuddy.askForPermission(),
        await plingBuddy.permissionStatus(),
        await plingBuddy.pushToken(),
        await plingBuddy.deleteRecipient(),
      ];
    });

    expect(answers, [false, PermissionStatus.notDetermined, null, DeletionOutcome.refused]);
    expect(
      reported.map((details) => (details.exception as PlatformException).code),
      everyElement('malformed_arguments'),
    );
    expect(reported.map((details) => details.library), everyElement('plingbuddy'));
  });

  test('error events are reported, silently when they pass by themselves', () async {
    final reported = await _reported(() async {
      await plingBuddy.logout();
      bridge.emit('error', {'code': 'invalid_argument', 'message': 'Bad email', 'field': 'email', 'transient': false});
      bridge.emit('error', {'code': 'unreachable', 'message': 'Offline', 'field': null, 'transient': true});
    });

    final errors = reported.map((details) => details.exception as PlingBuddyError).toList();
    expect(errors.map((error) => (error.code, error.field)), [('invalid_argument', 'email'), ('unreachable', null)]);
    expect(reported.map((details) => details.silent), [false, true]);
  });

  test('an identity token request is answered by the provider for that user', () async {
    final askedFor = <String>[];
    await plingBuddy.initialize(
      Configuration(
        applicationId: 'app',
        identityTokenProvider: (externalId) async {
          askedFor.add(externalId);
          return 'jwt-for-$externalId';
        },
      ),
    );

    bridge.emit('identityTokenRequested', {'requestId': 'r1', 'externalId': 'user-1'});
    await pumpEventQueue();

    expect(askedFor, ['user-1']);
    expect(bridge.received.last.command, 'provideIdentityToken');
    expect(bridge.received.last.arguments, {'requestId': 'r1', 'token': 'jwt-for-user-1'});
  });

  test('a provider that fails is reported by its type only, and answers a failure, not no token', () async {
    await plingBuddy.initialize(
      Configuration(
        applicationId: 'app',
        identityTokenProvider: (_) => Future.error(StateError('Authorization: Bearer app-session-secret')),
      ),
    );

    final reported = await _reported(() async {
      bridge.emit('identityTokenRequested', {'requestId': 'r1', 'externalId': 'user-1'});
    });

    final error = reported.single.exception as PlingBuddyError;
    expect(error.code, 'identity_setup_error');
    expect(error.message, contains('StateError'));
    expect(reported.single.toString(), isNot(contains('app-session-secret')));
    expect(bridge.received.last.command, 'provideIdentityToken');
    expect(bridge.received.last.arguments, {'requestId': 'r1', 'failed': true});
  });

  group('on a platform without a native SDK', () {
    for (final platform in [TargetPlatform.macOS, TargetPlatform.windows, TargetPlatform.linux]) {
      test('every call reports unsupported_platform and answers its default on ${platform.name}', () async {
        debugDefaultTargetPlatformOverride = platform;
        late Object? answers;

        final reported = await _reported(() async {
          await plingBuddy.initialize(const Configuration(applicationId: 'app'));
          answers = [
            await plingBuddy.askForPermission(),
            await plingBuddy.permissionStatus(),
            await plingBuddy.pushToken(),
            await plingBuddy.deleteRecipient(),
          ];
        });
        debugDefaultTargetPlatformOverride = null;

        expect(answers, [false, PermissionStatus.notDetermined, null, DeletionOutcome.refused]);
        expect(
          reported.map((details) => (details.exception as PlingBuddyError).code),
          everyElement('unsupported_platform'),
        );
        expect(reported, hasLength(5));
        expect(bridge.received, isEmpty);
      });
    }
  });
}
