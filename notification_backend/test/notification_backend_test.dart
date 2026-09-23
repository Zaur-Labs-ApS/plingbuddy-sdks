import 'package:flutter_test/flutter_test.dart';
import 'package:notification_backend/notification_backend.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/notification_backend_method_channel.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockNotificationBackendPlatform
    with MockPlatformInterfaceMixin
    implements NotificationBackendPlatform {
  @override
  Future<String?> getPlatformVersion() => Future.value('42');

  @override
  Future<String?> askForPermission({
    String? settingsTitle,
    String? settingsMessage,
    String? settingsOpenButton,
    String? settingsCancelButton,
  }) => Future.value('token');

  @override
  Future<String?> getToken() => Future.value('token');
}

void main() {
  final NotificationBackendPlatform initialPlatform = NotificationBackendPlatform.instance;

  test('$MethodChannelNotificationBackend is the default instance', () {
    expect(initialPlatform, isInstanceOf<MethodChannelNotificationBackend>());
  });

  test('getPlatformVersion', () async {
    NotificationBackend notificationBackendPlugin = NotificationBackend();
    MockNotificationBackendPlatform fakePlatform = MockNotificationBackendPlatform();
    NotificationBackendPlatform.instance = fakePlatform;

    expect(await notificationBackendPlugin.getPlatformVersion(), '42');
  });
}
