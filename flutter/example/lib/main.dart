import 'package:flutter/material.dart';
import 'package:notification_backend/notification_backend.dart';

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
/// prints it in the debug console, and the plugin sends it again by itself,
/// so the screen shows what was asked for rather than what reached the service.
class MyApp extends StatefulWidget {
  /// Creates the example app.
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final NotificationBackend _notificationBackend = NotificationBackend();
  final TextEditingController _externalIdController = TextEditingController();

  bool _ready = false;
  bool _busy = false;
  String? _token;
  String? _signedInAs;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    _notificationBackend.dispose();
    _externalIdController.dispose();
    super.dispose();
  }

  /// Connects without an external id, which keeps whichever user the device
  /// belongs to, or registers an anonymous recipient on first launch.
  Future<void> _connect() => _run(() async {
        await _notificationBackend.init(applicationId: applicationId, baseUrl: backendUrl, fetchUserLocaleAndTimezone: true);
        _ready = true;
      });

  /// Attaches the device to the user in the text field. If that fails, the
  /// device stays with its previous user until the plugin's next try succeeds.
  Future<void> _signIn() async {
    final externalId = _externalIdController.text.trim();
    if (externalId.isEmpty) return;
    await _run(() async {
      await _notificationBackend.init(
        applicationId: applicationId,
        baseUrl: backendUrl,
        externalId: externalId,
        fetchUserLocaleAndTimezone: true,
      );
      _signedInAs = externalId;
    });
  }

  /// Moves the device to a new anonymous recipient. If that fails, the plugin
  /// remembers it, also across restarts, and finishes it before its next write.
  Future<void> _logout() => _run(() async {
        await _notificationBackend.logout();
        _signedInAs = null;
      });

  Future<void> _askForPermission() => _run(() => _notificationBackend.askForPermission());

  /// Runs [action], then refreshes the token.
  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    await action();
    final token = await _notificationBackend.getToken();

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
            const Text('Failures are printed in the debug console, and the plugin tries again by itself.'),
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
          ],
        ),
      ),
    );
  }
}
