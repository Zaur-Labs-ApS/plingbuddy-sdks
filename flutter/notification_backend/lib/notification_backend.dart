import 'package:flutter/widgets.dart';
import 'package:notification_backend/common.dart';
import 'package:notification_backend/recipients.dart';
import 'package:notification_backend/subscriptions.dart';
import 'package:notification_backend/token_store.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'notification_backend_platform_interface.dart';

export 'notification_backend_exception.dart';

class NotificationBackend {
  static const _defaultBaseUrl = 'https://api.yourdomain.com';
  Uri _baseUrl = Uri.parse(_defaultBaseUrl);

  AppLifecycleListener? _lifecycleListener;
  late final TokenStore _tokenStore;
  late final RecipientService recipients;
  late final SubscriptionService subscriptions;

  late final PackageInfo _packageInfo;
  String? _externalId;
  RecipientData? _recipientData;

  /// Connects this device to the application [applicationId] on the backend
  /// at [baseUrl]: registers or updates the recipient (with [externalId] and
  /// [recipientData]) and syncs the push token if the device is subscribed.
  ///
  /// Ids stored for another [applicationId] or backend are discarded. If the
  /// backend no longer knows the stored recipient, a new one is registered and
  /// the device's subscription registered again under it.
  ///
  /// Throws a [NotificationBackendException] if the backend refuses a request
  /// or can't be reached, and an [UnsupportedError] on platforms other than
  /// iOS and Android, before anything is sent.
  Future<void> init({required String applicationId, String baseUrl = _defaultBaseUrl, String? externalId, RecipientData? recipientData}) async {
    // Fail before the native calls below, which would otherwise throw a
    // MissingPluginException that doesn't say what's wrong.
    currentPlatformNames();
    _baseUrl = Uri.parse(baseUrl);
    _externalId = externalId;
    _recipientData = recipientData;

    _lifecycleListener ??= AppLifecycleListener(
      onResume: _syncToken
    );
    _packageInfo = await PackageInfo.fromPlatform();
    final operatingSystemVersion = await NotificationBackendPlatform.instance.getOperatingSystemVersion() ?? '';

    _tokenStore = TokenStore();
    recipients = RecipientService(tokenStore: _tokenStore, applicationId: applicationId, baseUrl: _baseUrl);
    subscriptions = SubscriptionService(tokenStore: _tokenStore, applicationId: applicationId, baseUrl: _baseUrl, packageInfo: _packageInfo, operatingSystemVersion: operatingSystemVersion);

    await _tokenStore.load(scope: tokenScope(applicationId: applicationId, baseUrl: _baseUrl));
    final hadSubscription = await subscriptions.getSubscriptionId() != null;
    await recipients.createUpdateRecipient(externalId: externalId, recipientData: recipientData);

    final recipientId = await recipients.getRecipientId();
    if (hadSubscription && recipientId != null && await subscriptions.getSubscriptionId() == null) {
      // The recipient was registered again, and the backend deleted the old
      // subscription with the old recipient.
      await subscriptions.createUpdateSubscription(
        recipientId: recipientId,
        token: await NotificationBackendPlatform.instance.getToken(),
        reregisterRecipient: _reregisterRecipient,
      );
    }
    await _syncToken();
  }

  /// Asks the user for notification permission and records the answer as
  /// this device's subscription. Returns whether the device is subscribed, or
  /// false if no recipient is registered yet.
  ///
  /// Throws a [NotificationBackendException] if the backend refuses the
  /// subscription or can't be reached.
  Future<bool> askForPermission() async {
    String? token = await NotificationBackendPlatform.instance.askForPermission();
    String? recipientId = await recipients.getRecipientId();

    if (recipientId == null) {
      return false;
    }

    await subscriptions.createUpdateSubscription(
      recipientId: recipientId,
      token: token,
      reregisterRecipient: _reregisterRecipient,
    );
    return token != null;
  }

  Future<String?> getToken() async {
    String? token = await NotificationBackendPlatform.instance.getToken();
    return token;
  }

  Future<void> _syncToken() async {
    String? recipientId = await recipients.getRecipientId();
    String? subscriptionId = await subscriptions.getSubscriptionId();

    if (recipientId == null || subscriptionId == null) {
      return;
    }

    final String? token = await NotificationBackendPlatform.instance.getToken();
    final String? lastSeenDeviceToken = await subscriptions.getLastSeenToken();
    if (token == lastSeenDeviceToken) return;

    await subscriptions.createUpdateSubscription(
      recipientId: recipientId,
      token: token,
      reregisterRecipient: _reregisterRecipient,
    );
  }

  Future<String> _reregisterRecipient() =>
      recipients.reregisterRecipient(externalId: _externalId, recipientData: _recipientData);

  void dispose() => _lifecycleListener?.dispose();
}
