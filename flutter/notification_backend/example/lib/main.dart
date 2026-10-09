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
  String? _errorMessage;
  String? _token;
  String? _signedInAs;

  /// The external id of a sign-in that failed, which the plugin tries again
  /// before its next write.
  String? _unfinishedSignIn;

  /// Whether a logout failed, which the plugin remembers and finishes before
  /// its next write, also after a restart.
  bool _unfinishedLogout = false;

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

  Future<void> _signIn([String? retriedExternalId]) async {
    final externalId = retriedExternalId ?? _externalIdController.text.trim();
    if (externalId.isEmpty) return;
    await _run(() async {
      // Moving to the new user also leaves the previous one, so a pending
      // logout is replaced by this sign-in.
      _unfinishedLogout = false;
      try {
        await _notificationBackend.init(
          applicationId: applicationId,
          baseUrl: backendUrl,
          externalId: externalId,
          fetchUserLocaleAndTimezone: true,
        );
      } on Object {
        _signedInAs = null;
        _unfinishedSignIn = externalId;
        rethrow;
      }
      _signedInAs = externalId;
      _unfinishedSignIn = null;
    });
  }

  Future<void> _logout() => _run(() async {
        // The plugin drops an unfinished sign-in on logout, even if logout fails.
        _unfinishedSignIn = null;
        _signedInAs = null;
        try {
          await _notificationBackend.logout();
        } on Object {
          _unfinishedLogout = true;
          rethrow;
        }
        _unfinishedLogout = false;
      });

  Future<void> _askForPermission() => _run(() async {
        await _notificationBackend.askForPermission();
        // It finishes an unfinished sign-in or logout first, or throws.
        if (_unfinishedSignIn != null) {
          _signedInAs = _unfinishedSignIn;
          _unfinishedSignIn = null;
        }
        _unfinishedLogout = false;
      });

  /// Runs [action] and refreshes the token, showing any failure on screen
  /// rather than letting it go unhandled.
  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });

    String? errorMessage;
    try {
      await action();
    } on Object catch (failure) {
      errorMessage = failure.toString();
    }

    String? token;
    try {
      token = await _notificationBackend.getToken();
    } on Object catch (failure) {
      errorMessage ??= failure.toString();
    }

    if (!mounted) return;
    setState(() {
      _busy = false;
      _errorMessage = errorMessage;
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
            Text(_ready ? 'Connected to $backendUrl' : (_busy ? 'Connecting to $backendUrl…' : 'Not connected')),
            if (_errorMessage != null) ...[
              const SizedBox(height: 8),
              Text(_errorMessage!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            if (!_ready && !_busy)
              TextButton(onPressed: _connect, child: const Text('Retry')),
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
            if (_unfinishedSignIn != null) ...[
              Text(
                "Signing in as $_unfinishedSignIn didn't finish. The device stays with its previous user "
                'until it does; the plugin tries again before it next writes.',
              ),
              TextButton(
                onPressed: canAct ? () => _signIn(_unfinishedSignIn) : null,
                child: const Text('Retry sign-in'),
              ),
            ] else if (_unfinishedLogout)
              const Text(
                "Logging out didn't finish. The device stays with its previous user until it does; "
                'the plugin tries again before it next writes, also after a restart. Tap Log out to retry now.',
              )
            else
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
