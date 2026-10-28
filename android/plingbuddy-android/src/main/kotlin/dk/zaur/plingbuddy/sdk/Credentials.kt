package dk.zaur.plingbuddy.sdk

import android.util.Base64
import java.security.SecureRandom
import java.util.UUID

/**
 * Makes an installation's credentials from the device's cryptographic random
 * source, never a general-purpose one, which could be predicted.
 */
internal object Credentials {
    private const val SECRET_BYTES = 32
    private val random = SecureRandom()

    /** A random UUID version 4; `UUID.randomUUID` draws it from `SecureRandom`. */
    fun newInstallationId(): String = UUID.randomUUID().toString()

    /** 32 random bytes as unpadded base64url: 43 characters of `[A-Za-z0-9_-]`. */
    fun newInstallationSecret(): String {
        val bytes = ByteArray(SECRET_BYTES)
        random.nextBytes(bytes)
        return Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
    }
}
