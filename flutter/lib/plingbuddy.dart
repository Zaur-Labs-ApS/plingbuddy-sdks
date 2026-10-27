import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:plingbuddy/src/backend_client.dart';
import 'package:plingbuddy/src/common.dart';
import 'package:plingbuddy/src/device_events.dart';
import 'package:plingbuddy/src/device_locale.dart';
import 'package:plingbuddy/src/events.dart';
import 'package:plingbuddy/src/plingbuddy_exception.dart';
import 'package:plingbuddy/src/recipients.dart';
import 'package:plingbuddy/src/subscriptions.dart';
import 'package:plingbuddy/src/state_store.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'plingbuddy_platform_interface.dart';

export 'src/plingbuddy_exception.dart';
export 'src/recipients.dart' show RecipientData;
export 'src/subscriptions.dart' show SubscriptionData;

/// Registers this device with PlingBuddy and keeps its push
/// token in sync.
///
/// Call [init] once at startup, then [askForPermission] when the app wants to
/// offer notifications. Every backend write runs one at a time, in the order
/// it was requested, so overlapping calls and app resumes can't race.
///
/// No method throws, so the SDK can never crash the app. Errors go to
/// [FlutterError.onError] with `library == 'plingbuddy'`: being
/// offline and being rate limited by the service are expected and reported as
/// `silent`, so by default they're only printed in debug builds; anything else,
/// such as a wrong application id, is reported normally. A write that failed
/// because of the network, a server error or rate limiting is sent again by
/// itself while the app runs (see [init]).
class PlingBuddy {
  /// Creates an instance that talks to the backend over [httpClient], or over
  /// an `http.Client()` of its own if none is given, which [dispose] closes.
  ///
  /// Each request attempt gives up after [requestTimeout]. Transient failures
  /// are retried once per entry in [retryDelays], after waiting that long: a
  /// 503 always, and a network error, timeout, 502 or 504 only when sending
  /// the request twice can't create a duplicate record. A rate-limited request
  /// isn't retried right away; see [init] for how it's sent again.
  PlingBuddy({
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 20),
    List<Duration> retryDelays = const [Duration(milliseconds: 500), Duration(seconds: 2)],
  })  : _httpClient = httpClient,
        _requestTimeout = requestTimeout,
        _retryDelays = retryDelays;

  /// PlingBuddy's production service, the default `baseUrl` of [init].
  static const productionUrl = 'https://app.plingbuddy.com/';

  /// PlingBuddy's staging service, for trying an app against test data. Pass
  /// it as `baseUrl` to [init].
  static const stagingUrl = 'https://staging.plingbuddy.com/';

  final http.Client? _httpClient;
  final Duration _requestTimeout;
  final List<Duration> _retryDelays;
  BackendClient? _client;

  AppLifecycleListener? _lifecycleListener;
  late RecipientService _recipients;
  late SubscriptionService _subscriptions;

  /// Sends the native event queue; null until the first setup succeeded.
  EventService? _events;

  /// Queues device events; null until the first setup succeeded. Kept across
  /// [init] calls, so its checks run one at a time.
  DeviceEventRecorder? _deviceEvents;

  /// The store the latest setup loaded, which [_deviceEvents] reads.
  late StateStore _stateStore;

  /// The send of queued events in progress, see [_sendQueuedEvents].
  Future<void>? _sendingEvents;

  /// Whether queued events were asked to be sent while [_sendingEvents] ran,
  /// so it sends once more when it's done.
  bool _sendEventsAgain = false;

  /// Sends the queued events again once the wait the backend asked for after
  /// rate limiting them has passed; see [_sendUntilNothingNew].
  Timer? _eventRetryTimer;

  /// Sends the current state again after a write failed; see [_scheduleCatchUp].
  Timer? _catchUpTimer;

  /// How many catch-ups in a row were scheduled after the backend couldn't
  /// be reached or had a server error, which makes the next wait longer.
  int _failedCatchUps = 0;

  /// Whether the latest [init]'s setup succeeded, so the services a catch-up
  /// writes through belong to the application it named.
  bool _isSetUp = false;

  /// How many [init] calls haven't started their write yet. A catch-up in
  /// between, queued while such a call sets up, would write the previous
  /// call's values through the new setup, so it leaves the write to that call.
  int _initsWaitingToWrite = 0;

  /// Whether [dispose] was called and no [init] since, so nothing may
  /// schedule another catch-up or event send.
  bool _isDisposed = false;

  PackageInfo? _packageInfo;
  String? _operatingSystemVersion;
  String? _apnsEnvironment;

  /// The user the latest [init] with an external id named, kept until
  /// [logout] so a later [init] without one can't drop an unfinished switch.
  String? _externalId;

  /// The app's recipient data from the latest [init], with the device's
  /// language, region and time zone filled in when that [init] asked for them.
  RecipientData? _recipientData;
  SubscriptionData? _subscriptionData;

  /// The device's language, region and time zone, read by the latest [init]
  /// that asked for them, and null when it didn't or reading them failed.
  LocaleAndTimezone? _deviceLocale;

  /// The application and backend the latest [init] set up, for the state
  /// shared with the native side. Null before the first setup, so nothing is
  /// shared then.
  ({String applicationId, String baseUrl})? _sharedStateScope;

  /// What [_shareStateIfChanged] last shared successfully.
  ({String applicationId, String baseUrl, String? subscriptionId})? _lastSharedState;

  /// Completes once the services from the latest [init] are set up.
  Future<void>? _ready;

  /// The tail of the serial queue of backend writes, see [_enqueue].
  Future<void> _queue = Future.value();

  /// Connects this device to the application [applicationId] on the backend
  /// at [baseUrl]: registers or updates the recipient (with [externalId] and
  /// [recipientData]) and syncs the push token if notifications are enabled.
  /// A registered subscription is updated on every call, even when nothing
  /// changed, so the backend sees that the device is still in use.
  ///
  /// [baseUrl] is the service's root and defaults to [productionUrl]. Pass
  /// [stagingUrl] to use PlingBuddy's staging service, on every call: a call
  /// without it switches to production, which discards the ids stored for
  /// staging. It may include a path prefix such as
  /// `https://example.com/push`; the SDK's endpoints are resolved under it.
  /// [subscriptionData] is sent with every subscription write until the next
  /// [init], and sent again on its own when it changes.
  ///
  /// [showNotificationsInForeground] sets whether the service's notifications
  /// are shown while the app is in the foreground. Null keeps each platform's
  /// default: Android shows them, iOS hides them. Either way they're reported
  /// to the backend as shown or hidden.
  ///
  /// With [fetchUserLocaleAndTimezone], the device's region (as the
  /// recipient's country), language and IANA time zone name are read on every
  /// call and sent with the recipient, here and on [logout]. A field set in
  /// [recipientData] is sent as given; only the ones left null are filled in.
  /// A value the service wouldn't accept, such as a region that isn't a
  /// country, is left out. If reading them fails, the error is reported to
  /// [FlutterError.reportError] and the recipient is sent without them.
  ///
  /// It's safe to call again, for example to send changed [recipientData] or
  /// [subscriptionData].
  ///
  /// If a write fails because the service can't be reached, has a server
  /// error or rate limits it, everything the latest [init] asked for is sent
  /// again by itself while the app runs: after the wait the service asked
  /// for, or else after 30 seconds, doubling up to 15 minutes. A refusal that
  /// won't pass by itself, such as a wrong [applicationId], is only reported.
  ///
  /// Afterwards, also when it failed, the app being opened and a change of the
  /// notification permission are recorded, and events waiting on the device
  /// (such as a notification being opened) are sent in the background.
  /// Failing to record or send them never fails [init]; they wait for the
  /// next try.
  ///
  /// [externalId] identifies the user in the app. When the stored recipient
  /// is anonymous (the user signed in), it gets [externalId] and keeps the
  /// device, unless another recipient already has it; then the device is
  /// moved to that recipient. When the stored recipient has another external
  /// id (another user signed in), the device is moved to that user's
  /// recipient instead of renaming the stored one.
  ///
  /// A null [externalId] keeps the user an earlier call on this instance
  /// named, until [logout], or else the current recipient, whoever it belongs
  /// to; use [logout] to detach the device from a user. If attaching the
  /// device to the user fails, it stays with the stored recipient as it was,
  /// and [askForPermission], the sync on resume, the catch-up and later
  /// [init] calls, with or without [externalId], try again before writing
  /// anything.
  ///
  /// Ids stored for another [applicationId] or
  /// backend are discarded. If the backend no longer knows the stored
  /// recipient, a new one is registered and the device registered again
  /// under it.
  ///
  /// Never throws: errors go to [FlutterError.onError] (see
  /// [PlingBuddy]). On platforms other than iOS and Android, and with
  /// a [baseUrl] that isn't a URL, it reports that and does nothing else.
  Future<void> init({
    required String applicationId,
    String baseUrl = productionUrl,
    String? externalId,
    RecipientData? recipientData,
    SubscriptionData? subscriptionData,
    bool? showNotificationsInForeground,
    bool fetchUserLocaleAndTimezone = false,
  }) async {
    try {
      await _init(
        applicationId: applicationId,
        baseUrl: baseUrl,
        externalId: externalId,
        recipientData: recipientData,
        subscriptionData: subscriptionData,
        showNotificationsInForeground: showNotificationsInForeground,
        fetchUserLocaleAndTimezone: fetchUserLocaleAndTimezone,
      );
    } catch (error, stackTrace) {
      _reportError(error, stackTrace, 'while connecting the device to the notification service');
    }
  }

  Future<void> _init({
    required String applicationId,
    required String baseUrl,
    required String? externalId,
    required RecipientData? recipientData,
    required SubscriptionData? subscriptionData,
    required bool? showNotificationsInForeground,
    required bool fetchUserLocaleAndTimezone,
  }) async {
    // Fail before the native calls below, which would otherwise throw a
    // MissingPluginException that doesn't say what's wrong.
    currentPlatformNames();
    final backendUrl = normalizedBaseUrl(baseUrl);
    final calledAt = DateTime.now();
    _isDisposed = false;

    _initsWaitingToWrite++;
    var isWriteQueued = false;
    try {
      final ready = _enqueue(() => _setUp(
            applicationId: applicationId,
            baseUrl: backendUrl,
            showNotificationsInForeground: showNotificationsInForeground,
          ));
      _ready = ready;
      await ready;

      // Only now, so a resume during setup can't reach services that don't exist yet.
      _lifecycleListener ??= AppLifecycleListener(
        onResume: _syncOnResume,
        // A return from the background, not a resume after a system dialog or
        // Notification Center, which only makes the app inactive.
        onShow: () => DeviceEventRecorder.appBecameVisible(DateTime.now()),
        onHide: DeviceEventRecorder.appHidden,
      );
      if (_isAppVisible()) DeviceEventRecorder.appBecameVisible(calledAt);

      isWriteQueued = true;
      await _enqueueWrite(() async {
        _initsWaitingToWrite--;
        // Applied here rather than at the call, so a write queued before this
        // one, such as a logout, runs with the values that were current then
        // and can't undo the user this call names.
        if (externalId != null) _externalId = externalId;
        // Read in here rather than before queueing, which would let a write
        // asked for after this call, such as a logout, overtake it.
        _deviceLocale = fetchUserLocaleAndTimezone ? await _readDeviceLocale() : null;
        _recipientData = withDeviceLocale(recipientData, _deviceLocale);
        _subscriptionData = subscriptionData;
        await _writeCurrentState();
      }).whenComplete(_recordDeviceEvents).whenComplete(_sendQueuedEvents);
    } finally {
      // A failed setup never gets to its write.
      if (!isWriteQueued) _initsWaitingToWrite--;
    }
  }

  /// Sends what the latest [init] asked for: finishes a user switch or
  /// [logout] that failed earlier, updates the recipient and checks the
  /// subscription in. Run in [_enqueue], by [init] and by the catch-up.
  ///
  /// Once it succeeded, an earlier failure needs no catch-up anymore.
  Future<void> _writeCurrentState() async {
    final change = await _finishRecipientChange();
    // A claim already sent the recipient's fields along with its external id.
    if (change != _RecipientChange.switchedUser && change != _RecipientChange.claimedRecipient) {
      await _recipients.createUpdateRecipient(externalId: _externalId, recipientData: _recipientData);
    }
    // A move already wrote the subscription, or left none to check in.
    await _syncToken(checkIn: change == _RecipientChange.none || change == _RecipientChange.claimedRecipient);
    _catchUpTimer?.cancel();
    _catchUpTimer = null;
    _failedCatchUps = 0;
  }

  /// Detaches this device from the current user, for example when they sign
  /// out, so notifications for them no longer reach it.
  ///
  /// The device is moved to a new anonymous recipient (no external id, and no
  /// recipient data except the device's language, region and time zone when
  /// [init] read them) rather than just forgotten, so it stays reachable and
  /// the previous user's recipient keeps no subscription for it. Without a
  /// push token the old subscription can't be found again; it stays with the
  /// previous user, unsubscribed, and a new one is registered. Pass an
  /// external id to a later [init] to attach the device to a user again.
  ///
  /// If [init] couldn't move the device to the user it named, that move is
  /// dropped and the device leaves the recipient it's stored with.
  ///
  /// Never throws: errors go to [FlutterError.onError] (see
  /// [PlingBuddy]), including calling it before [init]. If the
  /// backend refuses a request or can't be reached, the device stays with
  /// the previous recipient, but the logout is remembered, also across
  /// launches: [init], [askForPermission], the sync on resume and the
  /// catch-up finish it before writing anything, and write nothing else if
  /// that fails again. An [init] with an external id replaces it, since
  /// moving to that user also leaves the previous one.
  Future<void> logout() async {
    try {
      await _whenReady();
      await _enqueueWrite(() async {
        _externalId = null;
        // They describe the device, not the user who signed out.
        _recipientData = withDeviceLocale(null, _deviceLocale);
        await _recipients.setPendingLogoutRecipientId(await _recipients.getRecipientId());
        await _moveToNewRecipient(_recipients.getPayload(recipientData: _recipientData));
        await _recipients.setPendingLogoutRecipientId(null);
        await _syncToken();
      });
    } catch (error, stackTrace) {
      _reportError(error, stackTrace, 'while logging the device out');
    }
  }

  /// Asks the user for notification permission and records the answer as
  /// this device's subscription. Returns whether the device is subscribed.
  ///
  /// If the user turned notifications off before, the system won't ask again,
  /// so a dialog offers to open the app's settings instead. [settingsTitle],
  /// [settingsMessage], [settingsOpenButton] and [settingsCancelButton]
  /// replace its English default texts.
  ///
  /// Waits for a running [init] to finish, and registers the recipient first
  /// if [init] couldn't. A user switch or [logout] that failed is finished
  /// first, and nothing is sent if it fails again.
  ///
  /// Never throws: errors go to [FlutterError.onError] (see
  /// [PlingBuddy]). If the subscription couldn't be sent, it still
  /// returns whether permission was granted. It returns false without asking
  /// if [init] was never called or its setup failed.
  ///
  /// A granted subscription that couldn't be sent is sent again later by
  /// itself, since the device then has a token to register with. A denial
  /// that couldn't be sent isn't: without a token there's nothing to find
  /// the device by, so the service learns about the unsubscribed device only
  /// when the app calls [askForPermission] again at a later point, for
  /// example the next time the user reaches the place where the app offers
  /// notifications. The system won't show its own prompt again after a
  /// denial, so that call shows the dialog offering the app's settings.
  Future<bool> askForPermission({
    String? settingsTitle,
    String? settingsMessage,
    String? settingsOpenButton,
    String? settingsCancelButton,
  }) async {
    String? token;
    try {
      await _whenReady();
      token = await PlingBuddyPlatform.instance.askForPermission(
        settingsTitle: settingsTitle,
        settingsMessage: settingsMessage,
        settingsOpenButton: settingsOpenButton,
        settingsCancelButton: settingsCancelButton,
      );
      final grantedToken = token;
      await _enqueueWrite(() async {
        await _finishRecipientChange();
        await _subscriptions.createUpdateSubscription(
          recipientId: await _ensureRecipient(),
          token: grantedToken,
          subscriptionData: _subscriptionData,
          reregisterRecipient: _reregisterRecipient,
        );
      }).whenComplete(_recordDeviceEvents).whenComplete(_sendQueuedEvents);
    } catch (error, stackTrace) {
      _reportError(error, stackTrace, 'while asking for notification permission');
    }
    return token != null;
  }

  /// Returns this device's push token if notifications are enabled, otherwise
  /// null. Never prompts and doesn't contact the backend.
  ///
  /// Never throws: if the native side fails, that goes to
  /// [FlutterError.onError] and it returns null.
  Future<String?> getToken() async {
    try {
      return await PlingBuddyPlatform.instance.getToken();
    } catch (error, stackTrace) {
      _reportError(error, stackTrace, 'while reading the push token');
      return null;
    }
  }

  /// Stops syncing the push token when the app resumes, stops sending failed
  /// writes and events again, and closes the HTTP client this instance
  /// created. A write still running finishes or fails without being sent
  /// again. Call [init] again before using it again.
  void dispose() {
    _isDisposed = true;
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    _eventRetryTimer?.cancel();
    _eventRetryTimer = null;
    _catchUpTimer?.cancel();
    _catchUpTimer = null;
    _client?.close();
    _client = null;
  }

  Future<void> _setUp({
    required String applicationId,
    required Uri baseUrl,
    required bool? showNotificationsInForeground,
  }) async {
    // Here rather than at the init() call, so a catch-up queued before this
    // setup still runs on the setup before it.
    _isSetUp = false;
    await _setShowInForeground(showNotificationsInForeground);
    final packageInfo = _packageInfo ??= await PackageInfo.fromPlatform();
    final operatingSystemVersion =
        _operatingSystemVersion ??= await PlingBuddyPlatform.instance.getOperatingSystemVersion() ?? '';
    // APNs tokens only work against the environment that issued them, so the
    // backend needs to know which one this build's tokens belong to.
    final isApple = currentPlatformNames().provider == 'apple';
    if (isApple) {
      _apnsEnvironment ??= await PlingBuddyPlatform.instance.getApnsEnvironment();
    }

    // Created here rather than in the constructor so that a test's
    // http.runWithClient around init() supplies the client.
    final client = _client ??= BackendClient(httpClient: _httpClient, timeout: _requestTimeout, retryDelays: _retryDelays);

    final stateStore = StateStore();
    await stateStore.load(scope: storeScope(applicationId: applicationId, baseUrl: baseUrl));
    _recipients = RecipientService(stateStore: stateStore, applicationId: applicationId, baseUrl: baseUrl, client: client);
    _subscriptions = SubscriptionService(
      stateStore: stateStore,
      applicationId: applicationId,
      baseUrl: baseUrl,
      packageInfo: packageInfo,
      operatingSystemVersion: operatingSystemVersion,
      environment: isApple ? apnsEnvironmentFor(_apnsEnvironment) : null,
      client: client,
    );
    _sharedStateScope = (applicationId: applicationId, baseUrl: baseUrl.toString());
    _events = EventService(applicationId: applicationId, baseUrl: baseUrl, client: client);
    _stateStore = stateStore;
    _deviceEvents ??= DeviceEventRecorder(
      stateStore: () => _stateStore,
      readSubscriptionId: () => _subscriptions.getSubscriptionId(),
    );
    _isSetUp = true;
  }

  /// Whether the app is on screen, or about to be: a launch in the
  /// background, e.g. to handle a push, doesn't count as opening it.
  bool _isAppVisible() {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
  }

  /// Queues the device events since the last call (the app being opened, a
  /// permission change) and, on iOS, `displayed` for the service's
  /// notifications iOS showed while the app wasn't running, so the send that
  /// follows includes them.
  ///
  /// Runs after a queued write, outside [_enqueue], and never throws, so it
  /// can't replace the write's error.
  Future<void> _recordDeviceEvents() async {
    final deviceEvents = _deviceEvents;
    if (deviceEvents == null) return;
    await deviceEvents.recordPending();
    if (currentPlatformNames().provider != 'apple') return;
    try {
      await PlingBuddyPlatform.instance.reportDeliveredNotifications(
        subscriptionId: await _subscriptions.getSubscriptionId(),
      );
    } catch (error, stackTrace) {
      FlutterError.reportError(FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'plingbuddy',
        context: ErrorDescription('while looking for notifications shown in the background'),
      ));
    }
  }

  /// Tells the native side whether to show notifications in the foreground.
  /// Sent on every [init], so passing null again restores the default.
  ///
  /// Never throws: a failure only means the previous choice, or the default,
  /// still applies, which isn't worth failing [init] for. Errors go to
  /// [FlutterError.onError].
  Future<void> _setShowInForeground(bool? show) async {
    try {
      await PlingBuddyPlatform.instance.setShowInForeground(show);
    } catch (error, stackTrace) {
      FlutterError.reportError(FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'plingbuddy',
        context: ErrorDescription('while setting whether notifications show in the foreground'),
      ));
    }
  }

  /// Reads the device's language, region and time zone, keeping only what the
  /// service accepts, or returns null if the native side fails, which is
  /// reported and never fails [init].
  Future<LocaleAndTimezone?> _readDeviceLocale() async {
    try {
      return usableLocaleAndTimezone(await PlingBuddyPlatform.instance.getLocaleAndTimezone());
    } catch (error, stackTrace) {
      FlutterError.reportError(FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'plingbuddy',
        context: ErrorDescription('while reading the device locale and time zone'),
      ));
      return null;
    }
  }

  Future<void> _whenReady() {
    final ready = _ready;
    if (ready == null) {
      throw StateError('Call PlingBuddy.init() before using it.');
    }
    return ready;
  }

  /// Runs [operation] after every write queued before it, even failed ones.
  /// [operation] must not call [_enqueue] itself, or it would wait for itself.
  ///
  /// Afterwards, also when it failed, the native side's state is brought up
  /// to date before the next operation starts, so it's shared in the order
  /// the ids changed. Every change of the ids happens in a queued operation.
  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _queue.then((_) => operation()).whenComplete(_shareStateIfChanged);
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// [_enqueue]s a backend write that is caught up when it fails (see
  /// [_scheduleCatchUp]).
  ///
  /// The catch-up is scheduled inside the queue, before the next operation
  /// starts. Scheduled from the caller instead, it could come after a later
  /// write that already succeeded and cancelled the waiting one, and send
  /// again for nothing.
  Future<T> _enqueueWrite<T>(Future<T> Function() write) => _enqueue(() async {
        try {
          return await write();
        } catch (error) {
          _scheduleCatchUp(error);
          rethrow;
        }
      });

  /// Shares the application, backend and subscription with the native side
  /// (the iOS Notification Service Extension, Android's messaging service) if
  /// they changed since they were last shared. A failed operation can have
  /// changed them too, for example a move that cleared the subscription id
  /// before its register failed.
  ///
  /// Never throws: errors go to [FlutterError.onError], and the state is
  /// shared again after the next operation.
  Future<void> _shareStateIfChanged() async {
    final scope = _sharedStateScope;
    if (scope == null) return;

    try {
      final state = (
        applicationId: scope.applicationId,
        baseUrl: scope.baseUrl,
        subscriptionId: await _subscriptions.getSubscriptionId(),
      );
      if (state == _lastSharedState) return;

      await PlingBuddyPlatform.instance.shareState(
        applicationId: state.applicationId,
        baseUrl: state.baseUrl,
        subscriptionId: state.subscriptionId,
      );
      _lastSharedState = state;
    } catch (error, stackTrace) {
      FlutterError.reportError(FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'plingbuddy',
        context: ErrorDescription('while sharing the subscription with the native side'),
      ));
    }
  }

  /// Finishes a user switch or [logout] that failed earlier, so that nothing
  /// is written under the recipient the device was meant to leave. Returns
  /// which of the two it finished, if any. Throws, without writing anything
  /// else, if the move fails again.
  ///
  /// A user named since the logout replaces it: the device either moves to
  /// that user, which leaves the previous one too, or already belongs to them.
  Future<_RecipientChange> _finishRecipientChange() async {
    if (_externalId != null) {
      final change = await _finishUserSwitch();
      await _recipients.setPendingLogoutRecipientId(null);
      return change;
    }

    final loggedOutRecipientId = await _recipients.getPendingLogoutRecipientId();
    if (loggedOutRecipientId == null) return _RecipientChange.none;
    // Once another recipient is stored, the logout got as far as a failed
    // subscription move, which the next write's register finishes.
    if (loggedOutRecipientId == await _recipients.getRecipientId()) {
      await _moveToNewRecipient(_recipients.getPayload(recipientData: _recipientData));
    }
    await _recipients.setPendingLogoutRecipientId(null);
    return _RecipientChange.finishedLogout;
  }

  /// Attaches the device to the user the latest [init] named, if the stored
  /// recipient isn't theirs yet, for example because that failed before.
  /// Runs before every write (see [_finishRecipientChange]), so nothing is
  /// written under the previous user while the app has switched.
  ///
  /// An anonymous recipient is claimed: it gets the external id and keeps the
  /// device. If another recipient already has that external id, the stored
  /// one belongs to another user, or a logout is leaving it, the device is
  /// moved to the user's recipient instead.
  ///
  /// The switch is finished once the new recipient is stored: the move clears
  /// the subscription id first, so if moving the subscription fails, the next
  /// write registers it under the new recipient, which moves it if it has a token.
  Future<_RecipientChange> _finishUserSwitch() async {
    final externalId = _externalId;
    final recipientId = await _recipients.getRecipientId();
    final storedExternalId = await _recipients.getExternalId();
    if (externalId == null || recipientId == null || externalId == storedExternalId) {
      return _RecipientChange.none;
    }

    final isLeavingRecipient = await _recipients.getPendingLogoutRecipientId() == recipientId;
    if (storedExternalId == null &&
        !isLeavingRecipient &&
        await _recipients.claimRecipient(externalId: externalId, recipientData: _recipientData)) {
      return _RecipientChange.claimedRecipient;
    }

    await _moveToNewRecipient(_recipients.getPayload(externalId: externalId, recipientData: _recipientData));
    return _RecipientChange.switchedUser;
  }

  /// Registers a recipient with [payload] and moves this device's
  /// subscription, if it has one, from the stored recipient to it.
  Future<void> _moveToNewRecipient(Map<String, Object?> payload) async {
    final hadSubscription = await _subscriptions.getSubscriptionId() != null;
    final recipientId = await _recipients.createRecipient(payload: payload);
    if (!hadSubscription) return;

    await _subscriptions.moveToRecipient(
      recipientId: recipientId,
      token: await PlingBuddyPlatform.instance.getToken(),
      subscriptionData: _subscriptionData,
      reregisterRecipient: _reregisterRecipient,
    );
  }

  Future<String> _ensureRecipient() async {
    return await _recipients.getRecipientId() ??
        await _recipients.createRecipient(
          payload: _recipients.getPayload(externalId: _externalId, recipientData: _recipientData),
        );
  }

  /// Sends the native push token and device fields to the backend if they
  /// changed since they were last sent, or always with [checkIn], since every
  /// subscription write tells the backend the device is still in use.
  /// Registers the device if it has a token but no subscription, which happens
  /// when permission was granted outside [askForPermission]:
  /// by default below Android 13, or by the user in iOS Settings.
  Future<void> _syncToken({bool checkIn = false}) async {
    final recipientId = await _recipients.getRecipientId();
    if (recipientId == null) return;

    final token = await PlingBuddyPlatform.instance.getToken();
    final seenAt = DateTime.now();
    if (await _subscriptions.getSubscriptionId() == null) {
      if (token == null) return;
    } else if (!checkIn && await _subscriptions.isUpToDate(token: token, subscriptionData: _subscriptionData)) {
      return;
    }

    final previousToken = await _subscriptions.getLastSeenToken();
    await _subscriptions.createUpdateSubscription(
      recipientId: recipientId,
      token: token,
      subscriptionData: _subscriptionData,
      reregisterRecipient: _reregisterRecipient,
    );
    // Only once the new token is stored, so a write that fails and is tried
    // again doesn't report it twice. Not awaited: it's queued on the device
    // event chain, which the send after this write waits for.
    if (previousToken != null && token != null && token != previousToken) {
      unawaited(_deviceEvents?.tokenRefreshed(seenAt));
    }
  }

  /// Like every public method, a resume hands its errors to
  /// [FlutterError.onError], and a failed write is caught up later.
  void _syncOnResume() {
    unawaited(_whenReady().then((_) => _enqueueWrite(() async {
          await _finishRecipientChange();
          await _syncToken();
        }).whenComplete(_recordDeviceEvents).whenComplete(_sendQueuedEvents)).catchError((Object error, StackTrace stackTrace) {
      _reportError(error, stackTrace, 'while syncing the push token after the app resumed');
    }));
  }

  /// Sends what the latest [init] asked for again after [error] made a write
  /// fail, if it's one that passes by itself:
  ///
  /// - rate limiting, after the wait the backend asked for;
  /// - the backend unreachable, timing out or answering a server error,
  ///   after 30 seconds, doubling with every failed catch-up up to 15
  ///   minutes, so an offline device doesn't keep trying every few seconds.
  ///
  /// Anything else, such as a wrong application id or a platform error, would
  /// fail the same way again, so it's only reported.
  ///
  /// There is at most one catch-up waiting: a newer failure replaces it, and
  /// a successful [_writeCurrentState] cancels it. The catch-up itself is a
  /// queued write, so it runs after every write asked for before it and reads
  /// the user and data the latest [init] set only then. It never sends an
  /// older [init]'s values over a newer one's: while an [init] is setting up,
  /// it leaves the write to that call.
  ///
  /// It sends again even a register whose answer was lost, which for an
  /// anonymous recipient can leave an orphaned duplicate on the backend.
  /// After [dispose], nothing is scheduled.
  void _scheduleCatchUp(Object error) {
    if (_isDisposed || error is! PlingBuddyException) return;
    final Duration wait;
    final statusCode = error.statusCode;
    if (error.isRateLimited) {
      wait = error.retryAfter ?? defaultRetryAfter;
    } else if (statusCode == null || statusCode >= 500) {
      wait = _catchUpBackoff(_failedCatchUps++);
    } else {
      return;
    }
    _catchUpTimer?.cancel();
    _catchUpTimer = Timer(wait, _catchUp);
  }

  static Duration _catchUpBackoff(int failedCatchUps) {
    const firstWait = Duration(seconds: 30);
    const longestWait = Duration(minutes: 15);
    // Capped before shifting, so a long offline spell can't overflow it.
    final wait = firstWait * (1 << min(failedCatchUps, 5));
    return wait > longestWait ? longestWait : wait;
  }

  void _catchUp() {
    _catchUpTimer = null;
    unawaited(_enqueueWrite(() async {
      // An init() since the failure whose setup failed left services that may
      // be another application's, which must not be written through. One
      // still waiting to write sends the current values itself.
      if (_isDisposed || !_isSetUp || _initsWaitingToWrite > 0) return;
      await _writeCurrentState();
    }).whenComplete(_recordDeviceEvents).whenComplete(_sendQueuedEvents).catchError((Object error, StackTrace stackTrace) {
      _reportError(error, stackTrace, 'while sending a write again that failed earlier');
    }));
  }

  /// Reports [error] to [FlutterError.onError], silently when it's expected.
  void _reportError(Object error, StackTrace stackTrace, String context) {
    FlutterError.reportError(FlutterErrorDetails(
      exception: error,
      stack: stackTrace,
      library: 'plingbuddy',
      context: ErrorDescription(context),
      silent: _isExpected(error),
    ));
  }

  /// Sends the events waiting in the native queue in the background, under
  /// the stored subscription. A call while a send is running doesn't start a
  /// second one, which could send the same batch twice; the running one sends
  /// once more when it's done, to pick up what was queued since.
  ///
  /// Runs outside [_enqueue], so a slow events endpoint never holds up a
  /// registration write. Errors go to [FlutterError.onError], like the resume
  /// sync's, and the events stay queued for the next call. When the backend
  /// rate limited them, that call also comes by itself, once the wait it
  /// asked for has passed.
  void _sendQueuedEvents() {
    if (_events == null || _isDisposed) return;
    if (_sendingEvents != null) {
      _sendEventsAgain = true;
      return;
    }
    _sendingEvents = _sendUntilNothingNew().whenComplete(() {
      _sendingEvents = null;
      // Its last round has ended, but its future completes a microtask later,
      // and a call in between only set the flag.
      if (_sendEventsAgain) _sendQueuedEvents();
    });
  }

  Future<void> _sendUntilNothingNew() async {
    do {
      _sendEventsAgain = false;
      try {
        // Read every round, together: an init() since the last round may have
        // set up another application, whose subscription only its service
        // may send under.
        await _events!.sendQueued(_subscriptions.getSubscriptionId);
      } catch (error, stackTrace) {
        if (error is PlingBuddyException && error.isRateLimited && !_isDisposed) {
          // One timer: a newer wait replaces an older one.
          _eventRetryTimer?.cancel();
          _eventRetryTimer = Timer(error.retryAfter ?? defaultRetryAfter, _sendQueuedEvents);
        }
        _reportError(error, stackTrace, 'while sending queued events');
      }
    } while (_sendEventsAgain);
  }

  Future<String> _reregisterRecipient() =>
      _recipients.reregisterRecipient(externalId: _externalId, recipientData: _recipientData);
}

/// Whether [error] is one that happens in normal use and is retried later by
/// itself: the backend unreachable (the device is offline) or rate limiting
/// the request. Such errors are reported as silent, so by default they're
/// only printed in debug builds.
bool _isExpected(Object error) =>
    error is PlingBuddyException && (error.statusCode == null || error.isRateLimited);

/// What `_finishRecipientChange` finished before a write.
enum _RecipientChange { none, claimedRecipient, switchedUser, finishedLogout }
