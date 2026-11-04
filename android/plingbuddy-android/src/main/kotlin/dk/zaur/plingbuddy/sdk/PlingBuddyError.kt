package dk.zaur.plingbuddy.sdk

/**
 * An error the SDK reports instead of throwing, to the platform log and to the
 * error listener the app set with [PlingBuddy.setErrorListener].
 *
 * It never carries a credential: no URL, installation id, secret, push token
 * or identity token.
 *
 * @property code What went wrong, one of the codes in `spec/api.md`, for
 *   example `invalid_argument` or `unreachable`.
 * @property message A description for developers, in English.
 * @property field The field the error concerns, by its API name (`email`,
 *   `externalId`, ...), or null.
 * @property transient Whether it will pass by itself: the SDK sends again later.
 */
data class PlingBuddyError(
    val code: String,
    val message: String,
    val field: String? = null,
    val transient: Boolean = false,
)

/** The error codes of `spec/api.md`, and whether each is transient. */
internal enum class ErrorCode(val wireName: String, val transient: Boolean = false) {
    NOT_INITIALIZED("not_initialized"),
    INVALID_ARGUMENT("invalid_argument"),
    UNREACHABLE("unreachable", transient = true),
    SERVER_ERROR("server_error", transient = true),
    ACCESS_DENIED("access_denied", transient = true),
    RATE_LIMITED("rate_limited", transient = true),
    INVALID_APPLICATION("invalid_application"),
    FIELD_REFUSED("field_refused"),
    EXTERNAL_ID_REFUSED("external_id_refused"),
    REQUEST_REFUSED("request_refused"),
    SETUP_ERROR("setup_error"),
    IDENTITY_SETUP_ERROR("identity_setup_error"),
    IDENTITY_MISMATCH("identity_mismatch"),
    IDENTITY_VERIFICATION_REQUIRED("identity_verification_required"),
    STORAGE_ERROR("storage_error"),
    PERMISSION_ERROR("permission_error"),
}

/** Data an app passed in that breaks a data rule; [field] is its API name. */
internal class InvalidArgument(val field: String, message: String) : Exception(message)

/** A framework's provider that failed or didn't answer in time; the framework reported it already. */
internal class IdentityTokenRequestFailed : Exception()
