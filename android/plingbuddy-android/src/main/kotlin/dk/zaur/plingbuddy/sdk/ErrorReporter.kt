package dk.zaur.plingbuddy.sdk

import android.util.Log

/**
 * Reports errors to the platform log and the app's error listener instead of
 * throwing. Messages are written by the SDK itself: a platform error's own
 * message usually holds the URL, which names the installation, so only its
 * type is ever mentioned.
 *
 * @param post Runs the listener call; the main thread in production.
 */
internal class ErrorReporter(private val post: (Runnable) -> Unit) {
    @Volatile
    var listener: ((PlingBuddyError) -> Unit)? = null

    fun report(code: ErrorCode, message: String, field: String? = null) {
        val error = PlingBuddyError(code.wireName, message, field, code.transient)
        // Info, not a warning, for what passes by itself: being offline is normal.
        if (code.transient) Log.i(TAG, "${code.wireName}: $message") else Log.w(TAG, "${code.wireName}: $message")
        val current = listener ?: return
        post { current(error) }
    }

    fun report(invalid: InvalidArgument) = report(ErrorCode.INVALID_ARGUMENT, invalid.message ?: "Invalid data", invalid.field)

    private companion object {
        const val TAG = "plingbuddy"
    }
}
