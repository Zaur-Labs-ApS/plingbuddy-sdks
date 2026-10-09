import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'notification_backend_platform_interface.dart';

/// An implementation of [NotificationBackendPlatform] that uses method channels.
class MethodChannelNotificationBackend extends NotificationBackendPlatform {
  /// The method channel used to interact with the native platform.
  @visibleForTesting
  final methodChannel = const MethodChannel('notification_backend');

  @override
  Future<String?> askForPermission({
    String? settingsTitle,
    String? settingsMessage,
    String? settingsOpenButton,
    String? settingsCancelButton,
  }) async {
    final token = await methodChannel.invokeMethod<String>(
      'askForPermission',
      {
        'settingsTitle': settingsTitle,
        'settingsMessage': settingsMessage,
        'settingsOpenButton': settingsOpenButton,
        'settingsCancelButton': settingsCancelButton,
      },
    );
    return token;
  }

  @override
  Future<String?> getToken() async {
    final token = await methodChannel.invokeMethod<String>(
      'getToken',
    );
    return token;
  }

  @override
  Future<String?> getOperatingSystemVersion() {
    return methodChannel.invokeMethod<String>('getOperatingSystemVersion');
  }

  @override
  Future<LocaleAndTimezone> getLocaleAndTimezone() async {
    final values = await methodChannel.invokeMapMethod<String, Object?>('getLocaleAndTimezone') ?? const {};
    return LocaleAndTimezone(
      language: values['language'] as String?,
      country: values['country'] as String?,
      timezone: values['timezone'] as String?,
    );
  }

  @override
  Future<String?> getApnsEnvironment() {
    return methodChannel.invokeMethod<String>('getApnsEnvironment');
  }

  @override
  Future<void> shareState({required String applicationId, required String baseUrl, String? subscriptionId}) {
    return methodChannel.invokeMethod<void>('shareState', {
      'applicationId': applicationId,
      'baseUrl': baseUrl,
      'subscriptionId': subscriptionId,
    });
  }

  @override
  Future<String> queueEvent({required String endpoint, String? subscriptionId, required Map<String, Object?> event}) async {
    final name = await methodChannel.invokeMethod<String>('queueEvent', {
      'endpoint': endpoint,
      'subscriptionId': subscriptionId,
      'event': event,
    });
    if (name == null) throw StateError('queueEvent answered without a name');
    return name;
  }

  @override
  Future<List<QueuedEvent>> pendingEvents() async {
    final events = await methodChannel.invokeListMethod<Map<Object?, Object?>>('pendingEvents') ?? const [];
    return [
      for (final event in events)
        QueuedEvent(
          name: event['name'] as String,
          endpoint: event['endpoint'] as String,
          subscriptionId: event['subscriptionId'] as String?,
          event: Map<String, Object?>.from(event['event'] as Map),
        ),
    ];
  }

  @override
  Future<void> removeEvents(List<String> names) {
    return methodChannel.invokeMethod<void>('removeEvents', {'names': names});
  }

  @override
  Future<void> setShowInForeground(bool? show) {
    return methodChannel.invokeMethod<void>('setShowInForeground', {'show': show});
  }

  @override
  Future<NotificationPermission> getPermissionStatus() async {
    final status = await methodChannel.invokeMethod<String>('getPermissionStatus');
    // A status a newer native side adds is taken as not decided, so it's
    // never reported as a change.
    return NotificationPermission.values.asNameMap()[status] ?? NotificationPermission.notDetermined;
  }

  @override
  Future<int> reportDeliveredNotifications({String? subscriptionId}) async {
    final count = await methodChannel.invokeMethod<int>('reportDeliveredNotifications', {'subscriptionId': subscriptionId});
    return count ?? 0;
  }
}
