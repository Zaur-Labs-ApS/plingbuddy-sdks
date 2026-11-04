import 'package:flutter/material.dart';
import 'package:plingbuddy/plingbuddy.dart';

/// The backend to register with, set with `--dart-define=BACKEND_URL=...`.
/// An Android emulator reaches the host machine at `http://10.0.2.2:8000`.
const backendUrl = String.fromEnvironment('BACKEND_URL', defaultValue: 'http://localhost:8000');

/// The application's id in the backend, set with `--dart-define=APPLICATION_ID=...`.
/// The default is an application in a local development database.
const applicationId = String.fromEnvironment(
  'APPLICATION_ID',
  defaultValue: '01a0a9ec-5b1a-7f2c-8d01-60c6dc1fbf6e',
);

void main() {
  runApp(const MyApp());
}

/// Demonstrates the plugin: connects on start, asks for permission, and signs
/// a user in and out to try attaching the device to users and moving it
/// between recipients.
///
/// The plugin never throws. What fails goes to `FlutterError.onError`, which
/// prints it in the debug console, and the SDK sends it again by itself, so
/// the screen shows what was asked for rather than what reached the service.
class MyApp extends StatefulWidget {
  /// Creates the example app.
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final PlingBuddy _plingBuddy = PlingBuddy();
  final TextEditingController _externalIdController = TextEditingController();

  bool _ready = false;
  bool _busy = false;
  String? _token;
  String? _signedInAs;
  DeletionOutcome? _deletion;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    _plingBuddy.dispose();
    _externalIdController.dispose();
    super.dispose();
  }

  /// Starts the SDK without an external id, which keeps whichever user the
  /// device belongs to, or an anonymous recipient on first launch.
  Future<void> _connect() => _run(() async {
        await _plingBuddy.initialize(
          const Configuration(applicationId: applicationId, baseUrl: backendUrl, fetchLocaleAndTimezone: true),
        );
        _ready = true;
      });

  /// Signs in the user in the text field: the anonymous recipient gets the
  /// external id, or the device moves to that user's recipient.
  Future<void> _signIn() async {
    final externalId = _externalIdController.text.trim();
    if (externalId.isEmpty) return;
    await _run(() async {
      await _plingBuddy.login(externalId);
      _signedInAs = externalId;
    });
  }

  /// Moves the device to a new anonymous recipient.
  Future<void> _logout() => _run(() async {
        await _plingBuddy.logout();
        _signedInAs = null;
      });

  /// Erases the current user's recipient on the service and forgets the user
  /// on the device.
  Future<void> _deleteRecipient() => _run(() async {
        final outcome = await _plingBuddy.deleteRecipient();
        _deletion = outcome;
        if (outcome == DeletionOutcome.deleted) _signedInAs = null;
      });

  Future<void> _askForPermission() => _run(() => _plingBuddy.askForPermission());

  /// Runs [action], then refreshes the token.
  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    await action();
    final token = await _plingBuddy.pushToken();

    if (!mounted) return;
    setState(() {
      _busy = false;
      _token = token;
    });
  }

  @override
  Widget build(BuildContext context) {
    final canAct = _ready && !_busy;

    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Plugin example app')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(_ready ? 'Using the service at $backendUrl' : 'Connecting to $backendUrl…'),
            const Text('Failures are printed in the debug console, and the SDK tries again by itself.'),
            const SizedBox(height: 16),
            Text(
              _token != null
                  ? 'The user has given permissions to notifications.\nToken: $_token'
                  : 'The user hasn\'t given permissions to notifications yet.',
            ),
            if (_token == null)
              FilledButton(
                onPressed: canAct ? _askForPermission : null,
                child: const Text('Ask for permission'),
              ),
            const SizedBox(height: 24),
            Text(_signedInAs == null ? 'No user signed in this session.' : 'Signed in as $_signedInAs'),
            TextField(
              controller: _externalIdController,
              decoration: const InputDecoration(labelText: 'External id'),
            ),
            Row(
              children: [
                FilledButton(onPressed: canAct ? _signIn : null, child: const Text('Sign in')),
                const SizedBox(width: 8),
                OutlinedButton(onPressed: canAct ? _logout : null, child: const Text('Log out')),
              ],
            ),
            const SizedBox(height: 24),
            if (_deletion != null) Text('Deletion: ${_deletion!.name}'),
            OutlinedButton(onPressed: canAct ? _deleteRecipient : null, child: const Text('Delete recipient')),
          ],
        ),
      ),
    );
  }
}
