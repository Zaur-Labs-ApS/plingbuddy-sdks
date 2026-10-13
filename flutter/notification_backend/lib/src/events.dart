import 'dart:math';

import 'package:notification_backend/notification_backend_platform_interface.dart';
import 'package:notification_backend/src/backend_client.dart';
import 'package:notification_backend/src/notification_backend_exception.dart';

/// The most events the backend takes in one request.
const int maxEventsPerBatch = 100;

/// The events endpoints, in the order they're sent: what happened to
/// notifications matters more than what happened to the device.
const List<String> eventEndpoints = ['notifications', 'devices'];

/// Formats [time] as the backend's `occurred_at`: ISO 8601 with milliseconds
/// and a UTC offset, e.g. `2026-10-07T11:30:00.123+02:00`, or `Z` for UTC
/// itself, like the Kotlin and Swift formatters.
///
/// The offset is the device's at [time], unless [offset] is given. Unlike
/// [DateTime.toIso8601String], the result always says which offset it's in.
String occurredAt(DateTime time, {Duration? offset}) {
  final utcOffset = offset ?? time.toLocal().timeZoneOffset;
  final wallClock = time.toUtc().add(utcOffset);
  String twoDigits(int value) => value.toString().padLeft(2, '0');

  final sign = utcOffset.isNegative ? '-' : '+';
  final offsetMinutes = utcOffset.inMinutes.abs();
  final zone = offsetMinutes == 0 ? 'Z' : '$sign${twoDigits(offsetMinutes ~/ 60)}:${twoDigits(offsetMinutes % 60)}';
  return '${wallClock.year.toString().padLeft(4, '0')}-${twoDigits(wallClock.month)}-${twoDigits(wallClock.day)}'
      'T${twoDigits(wallClock.hour)}:${twoDigits(wallClock.minute)}:${twoDigits(wallClock.second)}'
      '.${wallClock.millisecond.toString().padLeft(3, '0')}'
      '$zone';
}

/// Sends the events waiting in the native event queue to the backend, in
/// batches of at most [maxEventsPerBatch] per endpoint.
///
/// Native code queues an event before trying to send it once, and Dart adds
/// its own, so whatever is left is sent from here. Only Dart retries.
class EventService {
  /// Creates a service sending the events of [applicationId] to the backend at
  /// [baseUrl] through [client].
  EventService({required String applicationId, required Uri baseUrl, required BackendClient client})
      : _applicationId = applicationId,
        _baseUrl = baseUrl,
        _client = client;

  final String _applicationId;
  final Uri _baseUrl;
  final BackendClient _client;

  /// Sends the queued events of the stored subscription, which
  /// [readSubscriptionId] returns. Does nothing without one: the events wait
  /// until the device has a subscription.
  ///
  /// Events stamped with another subscription are removed without being sent,
  /// because an event belongs to the subscription it happened on, and that one
  /// has been replaced. Events stamped with none are sent under the stored one.
  ///
  /// A batch is removed once the backend stored it, and also when it answers
  /// 400, since sending it again would get the same answer. On any other
  /// failure the batch stays queued, and that endpoint's later batches wait for
  /// the next call; the other endpoint is still sent. The first such failure
  /// is then thrown as a [NotificationBackendException]. A 429 (rate limited)
  /// is such a failure: the events are kept, never dropped, and while the
  /// wait lasts the other endpoint fails without being sent.
  Future<void> sendQueued(Future<String?> Function() readSubscriptionId) async {
    if (await readSubscriptionId() == null) return;
    final platform = NotificationBackendPlatform.instance;

    final pending = await platform.pendingEvents();
    // Read again after the snapshot: an id is stored before it's shared with
    // native code, so every stamp in the snapshot is either this id or one it
    // replaced. Read before, a change in between would remove the new
    // subscription's events as replaced.
    final subscriptionId = await readSubscriptionId();
    if (subscriptionId == null) return;
    final replaced = [
      for (final event in pending)
        if (event.subscriptionId != null && event.subscriptionId != subscriptionId) event.name,
    ];
    if (replaced.isNotEmpty) await platform.removeEvents(replaced);

    NotificationBackendException? firstFailure;
    for (final endpoint in eventEndpoints) {
      final events = [
        for (final event in pending)
          if (event.endpoint == endpoint && (event.subscriptionId ?? subscriptionId) == subscriptionId) event,
      ];
      for (var start = 0; start < events.length; start += maxEventsPerBatch) {
        final batch = events.sublist(start, min(start + maxEventsPerBatch, events.length));
        try {
          await _client.send(
            'POST',
            _baseUrl.resolve('sdk/v1/events/$endpoint/'),
            {
              'application_id': _applicationId,
              'subscription_id': subscriptionId,
              'events': [for (final event in batch) event.event],
            },
            // Sending a batch twice is harmless: the backend counts
            // notifications, not events.
            idempotent: true,
            budget: RequestBudget.events,
          );
        } on NotificationBackendException catch (error) {
          if (error.statusCode != 400) {
            firstFailure ??= error;
            break;
          }
        }
        await platform.removeEvents([for (final event in batch) event.name]);
      }
    }
    if (firstFailure != null) throw firstFailure;
  }
}
