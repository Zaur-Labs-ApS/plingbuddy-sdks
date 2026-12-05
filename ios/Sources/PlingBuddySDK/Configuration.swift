import Foundation

/// How the SDK connects, passed to `PlingBuddy.initialize`.
public struct Configuration {
  /// The application's id, from its settings page in the PlingBuddy dashboard.
  public var applicationId: String
  /// The service's root. Leave it out for PlingBuddy's production service, or
  /// pass `PlingBuddy.stagingUrl`. Only `https`, or `http` for a local development backend.
  public var baseUrl: String
  /// Whether the service's notifications are shown while the app is in the
  /// foreground. Nil hides them, iOS's default.
  public var showNotificationsInForeground: Bool?
  /// Whether the device's language, region and time zone fill in the recipient fields the app hasn't set.
  public var fetchLocaleAndTimezone: Bool
  /// Asked for an identity token when the SDK needs one for the signed-in user;
  /// needed when the application has identity verification on. Kept in memory only.
  public var identityTokenProvider: IdentityTokenProvider?

  /// Creates a configuration for the application `applicationId`; the other values have defaults.
  public init(
    applicationId: String,
    baseUrl: String = PlingBuddy.productionUrl,
    showNotificationsInForeground: Bool? = nil,
    fetchLocaleAndTimezone: Bool = false,
    identityTokenProvider: IdentityTokenProvider? = nil
  ) {
    self.applicationId = applicationId
    self.baseUrl = baseUrl
    self.showNotificationsInForeground = showNotificationsInForeground
    self.fetchLocaleAndTimezone = fetchLocaleAndTimezone
    self.identityTokenProvider = identityTokenProvider
  }
}

/// Gives the SDK an identity token for a signed-in user, made by the app's own
/// backend after the user signed in there. The SDK never makes one itself.
///
/// Throw when there's none right now, for example while your backend is
/// unreachable: the SDK asks again later. Answer nil only when there's no
/// token for this user; after the service refused the request for identity,
/// that stops the sync until the next `login`, `logout` or `initialize`.
public typealias IdentityTokenProvider = (_ externalId: String) async throws -> String?

/// Optional fields of the current user's recipient. A field left nil is
/// unchanged; an empty string clears `email`, `country`, `language` or `timezone`.
public struct RecipientData {
  /// An email address.
  public var email: String?
  /// An ISO 3166-1 alpha-2 code such as `DK`, in either case.
  public var country: String?
  /// A language code or tag such as `da` or `pt-BR`.
  public var language: String?
  /// An IANA time zone name such as `Europe/Copenhagen`.
  public var timezone: String?
  /// JSON values by key. The service merges them into what it has, so a key left out isn't removed.
  public var metadata: [String: Any]?
  /// Which notifications the user wants; see `PlingBuddy.setNotificationPreference(_:)`.
  public var notificationPreference: NotificationPreference?

  /// Creates recipient data with the fields to set; leave out the ones to keep.
  public init(
    email: String? = nil, country: String? = nil, language: String? = nil, timezone: String? = nil, metadata: [String: Any]? = nil,
    notificationPreference: NotificationPreference? = nil
  ) {
    self.email = email
    self.country = country
    self.language = language
    self.timezone = timezone
    self.metadata = metadata
    self.notificationPreference = notificationPreference
  }
}

/// Which notifications a user wants. Campaigns are marked required or
/// promotional on the service, and a promotional one leaves out every user who
/// chose `required`. A user the service was never told about has `all`.
public enum NotificationPreference: String {
  /// Every notification, promotional ones included.
  case all
  /// Only the required ones, such as receipts and security alerts.
  case required
}

/// How `PlingBuddy.deleteRecipient()`'s first attempt ended.
public enum DeletionOutcome: String {
  /// The service erased the user's recipient, and the device forgot the user.
  case deleted
  /// It couldn't be done yet, for example offline; the SDK keeps trying, also after a relaunch.
  case pending
  /// The service won't delete it, or the device couldn't save the request; the user and their data stay as they were, and the reported error says why.
  case refused
}

/// Notification permission, as `PlingBuddy.permissionStatus()` reports it.
public enum PermissionStatus: String {
  case granted
  case provisional
  case denied
  case notDetermined

  /// Whether notifications are allowed.
  var isAllowed: Bool { self == .granted || self == .provisional }
}

/// The texts of the alert that offers the system Settings when notification
/// permission was denied. A text left nil uses the SDK's default.
public struct SettingsPrompt {
  public var title: String?
  public var message: String?
  public var openButton: String?
  public var cancelButton: String?

  /// Creates the alert's texts; a text left nil keeps the default.
  public init(title: String? = nil, message: String? = nil, openButton: String? = nil, cancelButton: String? = nil) {
    self.title = title
    self.message = message
    self.openButton = openButton
    self.cancelButton = cancelButton
  }
}
