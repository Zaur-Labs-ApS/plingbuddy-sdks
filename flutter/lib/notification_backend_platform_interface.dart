import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'notification_backend_method_channel.dart';

/// The native side of the plugin: asking for notification permission and
/// reading the push token and OS version. Replace [instance] to fake it in
/// tests or to provide another implementation.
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

  /// Returns the push token (hex-encoded APNs token on iOS, FCM token on
  /// Android) if notifications are enabled, otherwise null. Never prompts.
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

  /// Returns the device's language, region and time zone as the platform
  /// reports them, unchecked: the first of the user's languages as a BCP 47
  /// tag such as `da-DK`, the region of their locale settings such as `DK`,
  /// and the IANA time zone name such as `Europe/Copenhagen`.
  Future<LocaleAndTimezone> getLocaleAndTimezone() {
    throw UnimplementedError('getLocaleAndTimezone() has not been implemented.');
  }

  /// Returns the APNs environment this iOS build's push tokens belong to,
  /// `development` or `production`, read from the app's embedded provisioning
  /// profile. Simulator builds report `development`; builds without a profile
  /// (App Store, TestFlight) or with an unreadable one report `production`.
  ///
  /// iOS only: Android has no such method.
  Future<String?> getApnsEnvironment() {
    throw UnimplementedError('getApnsEnvironment() has not been implemented.');
  }

  /// Shares what the native side needs to report to the backend without
  /// Flutter ([applicationId], the normalized [baseUrl] and [subscriptionId]).
  /// A null [subscriptionId] removes the shared state.
  ///
  /// On iOS it goes to the App Group named in the app's Info.plist, for the
  /// Notification Service Extension, and does nothing if the app has none. On
  /// Android it goes to a SharedPreferences file the messaging service reads.
  ///
  /// Unlike the other methods this one does nothing by default, so a platform
  /// without a native side to share with needs no implementation.
  Future<void> shareState({required String applicationId, required String baseUrl, String? subscriptionId}) {
    return Future.value();
  }

  /// Adds [event] to the native event queue, stamped with [subscriptionId]
  /// (null if the device has none yet), to be sent to [endpoint]
  /// (`notifications` or `devices`). Returns the queued event's name.
  Future<String> queueEvent({required String endpoint, String? subscriptionId, required Map<String, Object?> event}) {
    throw UnimplementedError('queueEvent() has not been implemented.');
  }

  /// Returns the events in the native event queue, oldest first. Events too
  /// old to send are dropped first.
  Future<List<QueuedEvent>> pendingEvents() {
    throw UnimplementedError('pendingEvents() has not been implemented.');
  }

  /// Removes the queued events called [names], for example once they're sent.
  Future<void> removeEvents(List<String> names) {
    throw UnimplementedError('removeEvents() has not been implemented.');
  }

  /// Sets whether the notification service's notifications are shown while
  /// the app is in the foreground. Null means the platform's default: shown
  /// on Android, hidden on iOS. Android stores it for its messaging service.
  Future<void> setShowInForeground(bool? show) {
    throw UnimplementedError('setShowInForeground() has not been implemented.');
  }

  /// Returns whether the user allows this app's notifications. Never prompts.
  Future<NotificationPermission> getPermissionStatus() {
    throw UnimplementedError('getPermissionStatus() has not been implemented.');
  }

  /// Queues a `displayed` event, stamped with [subscriptionId], for each of
  /// the notification service's notifications in Notification Center that
  /// wasn't reported yet, without sending them, and returns how many. iOS
  /// reports nothing when it shows a notification while the app isn't
  /// running, so this is how those are found.
  ///
  /// iOS only: Android reports `displayed` when it posts a notification.
  Future<int> reportDeliveredNotifications({String? subscriptionId}) {
    throw UnimplementedError('reportDeliveredNotifications() has not been implemented.');
  }
}

/// Whether the user allows an app's notifications.
enum NotificationPermission {
  /// Notifications are allowed.
  granted,

  /// iOS only: notifications are delivered quietly, to Notification Center
  /// without alerts, until the user decides.
  provisional,

  /// The user turned notifications off, or didn't allow them.
  denied,

  /// The user wasn't asked yet, and the system can still ask.
  notDetermined,
}

/// The device's language, region and time zone, any of which may be missing.
class LocaleAndTimezone {
  /// Creates the values; null means the device reported none.
  const LocaleAndTimezone({this.language, this.country, this.timezone});

  /// A BCP 47 language tag, such as `da-DK` or `zh-Hant-TW`.
  final String? language;

  /// The region of the locale settings, normally an ISO 3166-1 alpha-2 code
  /// such as `DK`, but iOS may also report an area code such as `419`.
  final String? country;

  /// An IANA time zone name, such as `Europe/Copenhagen`.
  final String? timezone;
}

/// An event waiting in the native event queue.
class QueuedEvent {
  /// Creates a queued event; the native side gives each one its [name].
  const QueuedEvent({required this.name, required this.endpoint, this.subscriptionId, required this.event});

  /// Identifies the event in the queue, for [NotificationBackendPlatform.removeEvents].
  final String name;

  /// The backend endpoint it's sent to: `notifications` or `devices`.
  final String endpoint;

  /// The subscription the event happened on, or null if the device had none.
  final String? subscriptionId;

  /// The event as the backend takes it, e.g. `event_type` and `occurred_at`.
  final Map<String, Object?> event;
}
