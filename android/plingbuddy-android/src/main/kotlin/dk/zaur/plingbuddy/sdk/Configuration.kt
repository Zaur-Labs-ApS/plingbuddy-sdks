package dk.zaur.plingbuddy.sdk

/**
 * How the SDK connects, passed to [PlingBuddy.initialize].
 *
 * @property applicationId The application's id, from its settings page in the
 *   PlingBuddy dashboard.
 * @property baseUrl The service's root. Leave it out for PlingBuddy's
 *   production service, or pass [PlingBuddy.STAGING_URL]. Only `https`, or
 *   `http` for a local development backend.
 * @property showNotificationsInForeground Whether the service's notifications
 *   are shown while the app is in the foreground. Null shows them, Android's
 *   default.
 * @property fetchLocaleAndTimezone Whether the device's language, region and
 *   time zone fill in the recipient fields the app hasn't set.
 * @property identityTokenProvider Asked for an identity token when the SDK
 *   needs one for the signed-in user; needed when the application has identity
 *   verification on. Kept in memory only.
 */
data class Configuration @JvmOverloads constructor(
    val applicationId: String,
    val baseUrl: String = PlingBuddy.PRODUCTION_URL,
    val showNotificationsInForeground: Boolean? = null,
    val fetchLocaleAndTimezone: Boolean = false,
    val identityTokenProvider: IdentityTokenProvider? = null,
)

/**
 * Gives the SDK an identity token for a signed-in user, made by the app's own
 * backend after the user signed in there. The SDK never makes one itself.
 */
fun interface IdentityTokenProvider {
    /**
     * Returns an identity token for [externalId]. Throw when there's none
     * right now, for example while your backend is unreachable: the SDK asks
     * again later. Return null only when there's no token for this user; after
     * the service refused the request for identity, that stops the sync until
     * the next `login`, `logout` or `initialize`.
     */
    suspend fun identityToken(externalId: String): String?
}

/**
 * Optional fields of the current user's recipient, for
 * [PlingBuddy.setRecipientData] and [PlingBuddy.initialize]. A field left null
 * is unchanged; an empty string clears `email`, `country`, `language` or
 * `timezone`.
 *
 * @property email An email address.
 * @property country An ISO 3166-1 alpha-2 code such as `DK`, in either case.
 * @property language A language code or tag such as `da` or `pt-BR`.
 * @property timezone An IANA time zone name such as `Europe/Copenhagen`.
 * @property metadata JSON values by key. The service merges them into what it
 *   has, so a key left out isn't removed.
 * @property notificationPreference Which notifications the user wants; see
 *   [PlingBuddy.setNotificationPreference].
 */
data class RecipientData @JvmOverloads constructor(
    val email: String? = null,
    val country: String? = null,
    val language: String? = null,
    val timezone: String? = null,
    val metadata: Map<String, Any?>? = null,
    val notificationPreference: NotificationPreference? = null,
)

/**
 * Which notifications a user wants. Campaigns are marked required or
 * promotional on the service, and a promotional one leaves out every user who
 * chose [REQUIRED]. A user the service was never told about has [ALL].
 */
enum class NotificationPreference(internal val wireName: String) {
    /** Every notification, promotional ones included. */
    ALL("all"),

    /** Only the required ones, such as receipts and security alerts. */
    REQUIRED("required");

    internal companion object {
        fun fromWireName(wireName: String): NotificationPreference? = entries.firstOrNull { it.wireName == wireName }
    }
}

/** How [PlingBuddy.deleteRecipient]'s first attempt ended. */
enum class DeletionOutcome(internal val wireName: String) {
    /** The service erased the user's recipient, and the device forgot the user. */
    DELETED("deleted"),

    /** It couldn't be done yet, for example offline; the SDK keeps trying, also after a relaunch. */
    PENDING("pending"),

    /** The service won't delete it, or the device couldn't save the request; the user and their data stay as they were, and the reported error says why. */
    REFUSED("refused"),
}

/** Notification permission, as [PlingBuddy.permissionStatus] reports it. */
enum class PermissionStatus(internal val wireName: String) {
    GRANTED("granted"),
    PROVISIONAL("provisional"),
    DENIED("denied"),
    NOT_DETERMINED("notDetermined");

    /** Whether notifications are allowed. */
    internal val isAllowed: Boolean get() = this == GRANTED || this == PROVISIONAL

    internal companion object {
        fun fromWireName(wireName: String?): PermissionStatus? = entries.firstOrNull { it.wireName == wireName }
    }
}

/**
 * The texts of the dialog that offers the system Settings when notification
 * permission was denied for good. A text left null uses the SDK's default.
 */
data class SettingsPrompt @JvmOverloads constructor(
    val title: String? = null,
    val message: String? = null,
    val openButton: String? = null,
    val cancelButton: String? = null,
)
