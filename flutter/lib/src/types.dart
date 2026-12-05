import 'package:flutter/foundation.dart';

/// PlingBuddy's production service, the default `baseUrl`.
const productionUrl = 'https://app.plingbuddy.com/';

/// PlingBuddy's staging service, for trying an app against test data.
const stagingUrl = 'https://staging.plingbuddy.com/';

/// Answers an identity token for the signed-in user [externalId]. The SDK
/// asks when the application verifies identities and it needs a token, and
/// waits at most 10 seconds for the answer.
///
/// Throw when there's none right now, for example while your backend is
/// unreachable: the SDK asks again later. Answer null only when there's no
/// token for this user; after the service refused a request for identity,
/// that stops the sync until the next `login`, `logout` or `initialize`.
typedef IdentityTokenProvider = Future<String?> Function(String externalId);

/// How the SDK runs, passed to `PlingBuddy.initialize`.
@immutable
class Configuration {
  /// Creates a configuration for the application [applicationId], the id
  /// shown on the application's settings page in the PlingBuddy dashboard.
  ///
  /// - [baseUrl] is the service's root, [productionUrl] by default; pass
  ///   [stagingUrl] for staging. It must be `https`, except for a local
  ///   development backend (`localhost`, a loopback or private address).
  /// - [showNotificationsInForeground] says whether the service's
  ///   notifications are shown while the app is open. Null is the platform
  ///   default: Android shows them, iOS hides them.
  /// - With [fetchLocaleAndTimezone], the device's language, region and time
  ///   zone fill in the recipient fields the app hasn't set.
  /// - [identityTokenProvider] is for applications that verify identities.
  const Configuration({
    required this.applicationId,
    this.baseUrl = productionUrl,
    this.showNotificationsInForeground,
    this.fetchLocaleAndTimezone = false,
    this.identityTokenProvider,
  });

  /// The application's id, from its settings page in the dashboard.
  final String applicationId;

  /// The service's root URL.
  final String baseUrl;

  /// Whether the service's notifications show while the app is open; null is
  /// the platform default.
  final bool? showNotificationsInForeground;

  /// Whether the device's language, region and time zone fill in the
  /// recipient fields the app hasn't set.
  final bool fetchLocaleAndTimezone;

  /// Asked for an identity token when the SDK needs one.
  final IdentityTokenProvider? identityTokenProvider;
}

/// Fields of the current user's recipient. A field left null is unchanged,
/// and `""` clears [email], [country], [language] or [timezone].
@immutable
class RecipientData {
  /// Creates recipient data with the fields to set; leave out the ones to keep.
  const RecipientData({
    this.email,
    this.country,
    this.language,
    this.timezone,
    this.metadata,
    this.notificationPreference,
  });

  /// The recipient's email address.
  final String? email;

  /// An ISO 3166-1 alpha-2 country code such as `DK`.
  final String? country;

  /// A language tag such as `da` or `pt-BR`; the service keeps the language.
  final String? language;

  /// An IANA time zone name such as `Europe/Copenhagen`.
  final String? timezone;

  /// JSON values about the recipient. The service merges them into what it
  /// has, so a key can't be removed.
  final Map<String, Object?>? metadata;

  /// Which notifications the user wants; see
  /// `PlingBuddy.setNotificationPreference`.
  final NotificationPreference? notificationPreference;

  /// The fields that are set, as the bridge takes them.
  Map<String, Object?> toJson() => {
    'email': ?email,
    'country': ?country,
    'language': ?language,
    'timezone': ?timezone,
    'metadata': ?metadata,
    'notificationPreference': ?notificationPreference?.name,
  };
}

/// Which notifications a user wants. Campaigns are marked required or
/// promotional on the service, and a promotional one leaves out every user
/// who chose [required]. A user the service was never told about has [all].
enum NotificationPreference {
  /// Every notification, promotional ones included.
  all,

  /// Only the required ones, such as receipts and security alerts.
  required,
}

/// The texts of the dialog that offers the system Settings once notifications
/// were denied for good. A text left null keeps the SDK's English default.
@immutable
class SettingsPrompt {
  /// Creates the dialog's texts.
  const SettingsPrompt({this.title, this.message, this.openButton, this.cancelButton});

  /// The dialog's title.
  final String? title;

  /// The dialog's message.
  final String? message;

  /// The button that opens the system Settings.
  final String? openButton;

  /// The button that closes the dialog.
  final String? cancelButton;

  /// The texts that are set, as the bridge takes them.
  Map<String, Object?> toJson() => {
    'title': ?title,
    'message': ?message,
    'openButton': ?openButton,
    'cancelButton': ?cancelButton,
  };
}

/// How [PlingBuddy.deleteRecipient]'s first attempt ended.
enum DeletionOutcome {
  /// The service erased the user's recipient, and the device forgot the user.
  deleted,

  /// It couldn't be done yet, for example offline; the SDK keeps trying, also
  /// after a relaunch.
  pending,

  /// The service won't delete it, or the device couldn't save the request;
  /// the user and their data stay as they were, and the reported error says
  /// why.
  refused,
}

/// Whether the user allows notifications.
enum PermissionStatus {
  /// Notifications are allowed.
  granted,

  /// iOS only: notifications are delivered quietly, to Notification Center.
  provisional,

  /// Notifications are off.
  denied,

  /// The user hasn't been asked yet.
  notDetermined,
}

/// An error the SDK reported. Errors never carry the device's credentials,
/// push token or identity token.
class PlingBuddyError implements Exception {
  /// Creates an error with the SDK's [code] and [message], the [field] it
  /// concerns if any, and whether it's [transient].
  const PlingBuddyError({required this.code, required this.message, this.field, this.transient = false});

  /// What went wrong, such as `invalid_argument` or `unreachable`; the codes
  /// are listed at https://docs.plingbuddy.com/latest/flutter/errors/.
  final String code;

  /// An English description, for developers.
  final String message;

  /// The API field the error concerns, such as `email`, or null.
  final String? field;

  /// Whether it passes by itself: the SDK sends again later.
  final bool transient;

  @override
  String toString() => 'PlingBuddyError($code${field == null ? '' : ', $field'}): $message';
}
