import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'src/types.dart' as types;
import 'src/types.dart';

export 'src/types.dart'
    show
        Configuration,
        DeletionOutcome,
        IdentityTokenProvider,
        NotificationPreference,
        PermissionStatus,
        PlingBuddyError,
        RecipientData,
        SettingsPrompt;

/// Registers this device with PlingBuddy, the notification service hosted by
/// Zaur Labs, keeps it in sync, and reports what happens to the service's
/// notifications.
///
/// The work is done by the native Android and iOS SDKs; this class forwards
/// each call to them. Call [initialize] once at startup, then
/// [askForPermission] when the app wants to offer notifications. Every call
/// returns once its change is saved on the device; the SDK sends it itself
/// and sends again later when the service can't be reached.
///
/// The SDK is one per process: every instance talks to it, and the latest
/// [initialize]'s identity token provider answers its requests.
///
/// No method throws. Errors go to [FlutterError.onError] with
/// `library == 'plingbuddy'`, as a [PlingBuddyError]. The ones that pass by
/// themselves ([PlingBuddyError.transient], such as being offline) are
/// `silent`, so by default they're only printed in debug builds. On platforms
/// without a native SDK (web, desktop) every call reports
/// `unsupported_platform` and answers its default.
class PlingBuddy {
  /// Creates a handle on the SDK.
  PlingBuddy();

  /// PlingBuddy's production service, the default `baseUrl` of [Configuration].
  static const productionUrl = types.productionUrl;

  /// PlingBuddy's staging service, for trying an app against test data. Pass
  /// it as `baseUrl` to [Configuration].
  static const stagingUrl = types.stagingUrl;

  static const _commands = MethodChannel('plingbuddy');
  static const _events = EventChannel('plingbuddy/events');
  static StreamSubscription<Object?>? _subscription;
  static IdentityTokenProvider? _identityTokenProvider;

  /// Starts the SDK, or applies new values when called again.
  ///
  /// A non-null [externalId] is the signed-in user, like [login] without a
  /// token; null keeps the stored user. Only the [recipientData] fields that
  /// differ from what was set before are sent. [deviceProperties], JSON
  /// values about the device, replace the stored ones; null keeps them.
  Future<void> initialize(
    Configuration configuration, {
    String? externalId,
    RecipientData? recipientData,
    Map<String, Object?>? deviceProperties,
  }) async {
    _identityTokenProvider = configuration.identityTokenProvider;
    await _send('initialize', {
      'applicationId': configuration.applicationId,
      'baseUrl': configuration.baseUrl,
      'showNotificationsInForeground': configuration.showNotificationsInForeground,
      'fetchLocaleAndTimezone': configuration.fetchLocaleAndTimezone,
      'hasIdentityTokenProvider': configuration.identityTokenProvider != null,
      'externalId': externalId,
      'recipientData': recipientData?.toJson(),
      'deviceProperties': deviceProperties,
    });
  }

  /// Signs in the app's user [externalId], with an [identityToken] for them
  /// when the application verifies identities. Signing in another user
  /// clears the recipient data, tags and identity token of the previous one.
  Future<void> login(String externalId, {String? identityToken}) =>
      _send('login', {'externalId': externalId, 'identityToken': identityToken});

  /// Signs the user out: the device moves to a new anonymous recipient.
  Future<void> logout() => _send('logout', const {});

  /// Sets fields of the current user's recipient. A field left null is
  /// unchanged; `""` clears it.
  Future<void> setRecipientData(RecipientData recipientData) => _send('setRecipientData', recipientData.toJson());

  /// Sets which notifications the current user wants: all of them, or only
  /// the required ones. It belongs to the user, so the last call from any of
  /// their devices sets it. A login from anonymous doesn't send the device's
  /// choice, so an existing user keeps theirs; call this again after [login]
  /// to apply it.
  Future<void> setNotificationPreference(NotificationPreference preference) =>
      _send('setNotificationPreference', {'preference': preference.name});

  /// Sets tags of the current user's recipient: each value a string, a
  /// number or a bool.
  Future<void> setTags(Map<String, Object> tags) => _send('setTags', {'tags': tags});

  /// Removes tags of the current user's recipient by their keys.
  Future<void> removeTags(List<String> keys) => _send('removeTags', {'keys': keys});

  /// Replaces the device's properties, JSON values sent in full with every
  /// update. The service merges them into what it has, so a key left out
  /// isn't removed there.
  Future<void> setDeviceProperties(Map<String, Object?> properties) =>
      _send('setDeviceProperties', {'properties': properties});

  /// Erases the current user's recipient on the service, with all their
  /// devices, notifications and events, for the app's "delete my account". It
  /// can't be undone. Once deleted, the device forgets the user and their
  /// data, and is anonymous.
  ///
  /// The deletion is saved on the device and sent until the service answers
  /// it for good, also after a relaunch. Calls made meanwhile are applied
  /// after it. A signed-in user can only be deleted when the application
  /// verifies identities; otherwise the answer is [DeletionOutcome.refused]
  /// with `identity_verification_required`, and the app's backend has to
  /// erase the user another way.
  ///
  /// Answers how the first attempt ended: [DeletionOutcome.deleted],
  /// [DeletionOutcome.pending] (the SDK keeps trying) or
  /// [DeletionOutcome.refused] (reported as an error).
  Future<DeletionOutcome> deleteRecipient() async {
    final outcome = await _send('deleteRecipient', const {});
    return DeletionOutcome.values.asNameMap()[outcome] ?? DeletionOutcome.refused;
  }

  /// Asks for notification permission and answers whether notifications are
  /// allowed afterwards.
  ///
  /// It shows the system prompt while the system still can. Once the user
  /// denied it for good, it shows a dialog offering the system Settings
  /// instead, with the texts of [settingsPrompt], and answers false.
  Future<bool> askForPermission({SettingsPrompt? settingsPrompt}) async {
    final allowed = await _send('askForPermission', {'settingsPrompt': settingsPrompt?.toJson()});
    return allowed is bool && allowed;
  }

  /// The current notification permission, without prompting.
  Future<PermissionStatus> permissionStatus() async {
    final status = await _send('permissionStatus', const {});
    return PermissionStatus.values.asNameMap()[status] ?? PermissionStatus.notDetermined;
  }

  /// The device's push token (FCM on Android, APNs as hex on iOS) while
  /// notifications are allowed, otherwise null. Never prompts.
  Future<String?> pushToken() async {
    final token = await _send('pushToken', const {});
    return token is String ? token : null;
  }

  /// Stops receiving the SDK's errors and identity token requests. The SDK
  /// keeps them until the next call, which starts receiving again.
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
  }

  /// Runs the bridge command [command] with [arguments], leaving out the
  /// null ones, and answers its decoded result, or null after reporting why
  /// it couldn't run.
  static Future<Object?> _send(String command, Map<String, Object?> arguments) async {
    if (kIsWeb || (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS)) {
      _report(const PlingBuddyError(code: 'unsupported_platform', message: 'PlingBuddy runs on Android and iOS only'));
      return null;
    }
    _listen();
    try {
      final argumentsJson = jsonEncode({
        for (final entry in arguments.entries)
          if (entry.value != null) entry.key: entry.value,
      });
      final resultJson = await _commands.invokeMethod<String>(command, argumentsJson);
      return resultJson == null ? null : jsonDecode(resultJson);
    } catch (error, stackTrace) {
      _report(error, stackTrace);
      return null;
    }
  }

  static void _listen() {
    _subscription ??= _events.receiveBroadcastStream().listen(_onEvent, onError: _report);
  }

  /// Handles a bridge event, which arrives as `[name, payloadJson]`.
  static void _onEvent(Object? event) {
    try {
      final [name as String, payloadJson as String] = event as List<Object?>;
      final payload = jsonDecode(payloadJson) as Map<String, Object?>;
      switch (name) {
        case 'error':
          _report(
            PlingBuddyError(
              code: payload['code'] as String,
              message: payload['message'] as String,
              field: payload['field'] as String?,
              transient: payload['transient'] == true,
            ),
          );
        case 'identityTokenRequested':
          unawaited(_answerIdentityTokenRequest(payload['requestId'] as String, payload['externalId'] as String));
      }
    } catch (error, stackTrace) {
      _report(error, stackTrace);
    }
  }

  static Future<void> _answerIdentityTokenRequest(String requestId, String externalId) async {
    Map<String, Object?> reply;
    try {
      reply = {'requestId': requestId, 'token': await _identityTokenProvider?.call(externalId)};
    } catch (error) {
      // Only the type: the provider's own error can hold its credentials, such as a request's Authorization header.
      _report(
        PlingBuddyError(
          code: 'identity_setup_error',
          message: 'The identity token provider failed with ${error.runtimeType}; the SDK asks again later',
        ),
      );
      reply = {'requestId': requestId, 'failed': true};
    }
    await _send('provideIdentityToken', reply);
  }

  static void _report(Object error, [StackTrace? stackTrace]) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'plingbuddy',
        context: ErrorDescription('reported by the PlingBuddy SDK'),
        silent: error is PlingBuddyError && error.transient,
      ),
    );
  }
}
