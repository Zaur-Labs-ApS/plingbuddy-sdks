import 'package:flutter/foundation.dart';
import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/src/events.dart';
import 'package:notification_backend/src/state_store.dart';

/// Queues the device events (`app_opened`, permission changes and
/// `token_refreshed`) in the native event queue, where [EventService] sends
/// them from.
///
/// Its operations run one after another on a chain of its own, so a
/// permission check can't read the stored permission while another is about
/// to change it. A `NotificationBackend` keeps one recorder across its
/// `init()` calls for that reason. Nothing on the chain waits for the
/// facade's write queue, so it can't wait for itself. It never throws: an
/// event that couldn't be queued is reported to [FlutterError.onError] and
/// skipped.
class DeviceEventRecorder {
  /// Creates a recorder that stores the last permission in the store
  /// [stateStore] returns, read at each use since every `init()` loads a new
  /// one, and stamps events with the subscription [readSubscriptionId]
  /// returns.
  DeviceEventRecorder({
    required StateStore Function() stateStore,
    required Future<String?> Function() readSubscriptionId,
  })  : _stateStore = stateStore,
        _readSubscriptionId = readSubscriptionId;

  final StateStore Function() _stateStore;
  final Future<String?> Function() _readSubscriptionId;

  Future<void> _chain = Future.value();

  /// Whether the app has been reported opened since it last went to the
  /// background. Process-wide, like the app's visibility.
  static bool _openedThisVisit = false;

  /// When the app was opened, until a recorder queues `app_opened` for it.
  static DateTime? _pendingOpenedAt;

  /// Notes that the app became visible at [time]: launched, or back from the
  /// background. Only the first time per visit counts, until [appHidden].
  /// [recordPending] queues the event.
  static void appBecameVisible(DateTime time) {
    if (_openedThisVisit) return;
    _openedThisVisit = true;
    _pendingOpenedAt = time;
  }

  /// Notes that the app went to the background, so becoming visible again
  /// counts as opening it.
  static void appHidden() {
    _openedThisVisit = false;
  }

  /// Forgets the process-wide visit, as a new process starts, or with
  /// [alreadyOpened] as if its opening had been recorded. For tests.
  @visibleForTesting
  static void resetVisit({bool alreadyOpened = false}) {
    _openedThisVisit = alreadyOpened;
    _pendingOpenedAt = null;
  }

  /// Queues `app_opened` if the app was opened since the last call, then
  /// checks the permission (see [checkPermission]).
  Future<void> recordPending() => _onChain(() async {
        final openedAt = _pendingOpenedAt;
        _pendingOpenedAt = null;
        if (openedAt != null) await _queue('app_opened', openedAt);
        await _checkPermission(DateTime.now());
      });

  /// Queues `token_refreshed` at [time]: the platform issued a new push token
  /// in place of one that was sent before.
  Future<void> tokenRefreshed(DateTime time) => _onChain(() => _queue('token_refreshed', time));

  /// Reads the notification permission and, if it differs from the one last
  /// seen, queues the matching event at [time]. Every reading is stored; a
  /// change to [NotificationPermission.notDetermined] isn't reported, since
  /// the backend has no such event. The first reading on a subscription
  /// counts as a change.
  Future<void> checkPermission(DateTime time) => _onChain(() => _checkPermission(time));

  Future<void> _checkPermission(DateTime time) async {
    final permission = await NotificationBackendPlatform.instance.getPermissionStatus();
    final stateStore = _stateStore();
    if (permission.name == await stateStore.getValue(key: lastPermissionSPKey)) return;

    final eventType = switch (permission) {
      NotificationPermission.granted => 'permission_granted',
      NotificationPermission.provisional => 'permission_provisional',
      NotificationPermission.denied => 'permission_denied',
      NotificationPermission.notDetermined => null,
    };
    if (eventType != null) await _queue(eventType, time);
    // Stored only once queued, so a failure to queue is retried next time.
    await stateStore.setValue(key: lastPermissionSPKey, value: permission.name);
  }

  Future<void> _queue(String eventType, DateTime time) async {
    await NotificationBackendPlatform.instance.queueEvent(
      endpoint: 'devices',
      subscriptionId: await _readSubscriptionId(),
      event: {'event_type': eventType, 'occurred_at': occurredAt(time)},
    );
  }

  /// Runs [operation] after every operation started before it, and reports
  /// its error instead of throwing it.
  Future<void> _onChain(Future<void> Function() operation) {
    final result = _chain.then((_) => operation()).catchError((Object error, StackTrace stackTrace) {
      FlutterError.reportError(FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'notification_backend',
        context: ErrorDescription('while recording a device event'),
      ));
    });
    _chain = result;
    return result;
  }
}
