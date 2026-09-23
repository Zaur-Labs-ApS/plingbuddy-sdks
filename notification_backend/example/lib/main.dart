import 'package:flutter/material.dart';
import 'package:notification_backend/notification_backend.dart';

const backendUrl = String.fromEnvironment(
  'BACKEND_URL',
  defaultValue: 'http://localhost:8000',
);
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final NotificationBackend _notificationBackend = NotificationBackend();
  String? _token;

  @override
  void initState() {
    super.initState();
    initalizeBackend();
  }

  void initalizeBackend() async {
    await _notificationBackend.init(
      applicationId: "01a0a9ec-5b1a-7f2c-8d01-60c6dc1fbf6e",
      externalId: "this-is-a-test-user",
      baseUrl: backendUrl,
    );
  }

  void getToken() async {
    final token = await _notificationBackend.getToken();
    setState(() {
      _token = token;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Plugin example app')),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                _token != null
                    ? 'The user has given permissions to notifications.\nToken: $_token'
                    : 'The user hasn\'t given permissions to notifications yet.',
              ),
              if (_token == null)
              TextButton(onPressed: () async {
                await _notificationBackend.askForPermission();
                final token = await _notificationBackend.getToken();
                setState(() {
                  _token = token;
                });
              }, child: Text("Ask for permission"))
            ],
          ),
        ),
      ),
    );
  }
}
