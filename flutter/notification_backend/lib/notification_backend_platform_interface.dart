import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'notification_backend_method_channel.dart';

abstract class NotificationBackendPlatform extends PlatformInterface {
  /// Constructs a NotificationBackendPlatform.
  NotificationBackendPlatform() : super(token: _token);

  static final Object _token = Object();

  static NotificationBackendPlatform _instance = MethodChannelNotificationBackend();

  /// The default instance of [NotificationBackendPlatform] to use.
  ///
  /// Defaults to [MethodChannelNotificationBackend].
  static NotificationBackendPlatform get instance => _instance;

  /// Platform-specific implementations should set this with their own
  /// platform-specific class that extends [NotificationBackendPlatform] when
  /// they register themselves.
  static set instance(NotificationBackendPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  /// Asks for notification permission and returns the push token, or null if
  /// not authorized. If permission was denied before, shows an alert offering
  /// to open Settings; the optional texts override that alert's defaults.
  Future<String?> askForPermission({
    String? settingsTitle,
    String? settingsMessage,
    String? settingsOpenButton,
    String? settingsCancelButton,
  }) {
    throw UnimplementedError('askForPermission() has not been implemented.');
  }

  Future<String?> getToken() {
    throw UnimplementedError('getToken() has not been implemented.');
  }

  /// Returns the short version of the operating system the app runs on, such
  /// as `14` on Android or `17.5` on iOS, or null if the platform reports none.
  ///
  /// Unlike `Platform.operatingSystemVersion`, which is the full kernel
  /// description on Android, this is short enough for the backend's
  /// `operating_system_version` field.
  Future<String?> getOperatingSystemVersion() {
    throw UnimplementedError('getOperatingSystemVersion() has not been implemented.');
  }
}
