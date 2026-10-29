package dk.zaur.plingbuddy.sdk

import android.content.Context
import android.util.Log
import java.io.File
import java.io.IOException
import java.util.UUID

internal const val EXTRA_TAP_KEY = "dk.zaur.plingbuddy.tap_key"

/**
 * A random key per install that the SDK puts in its notifications' tap
 * intents, so [Taps] reports only taps it created. The launch activity is
 * exported, so any app can start it with a made-up notification id, but no
 * other app can read a `PendingIntent`'s extras. Unlike a list of posted ids,
 * it never forgets an old notification still in the tray.
 *
 * Kept in `noBackupFilesDir`, so a restored backup doesn't bring another
 * device's key.
 */
internal object TapKey {
    private const val TAG = "plingbuddy"
    private const val FILE_NAME = "plingbuddy_tap_key"
    private val KEY = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")

    @Volatile
    private var cached: String? = null

    /**
     * The key, made on first use. Null if it can't be read or stored (for
     * example in direct boot), and then tried again on the next call.
     */
    fun get(context: Context): String? = cached ?: synchronized(this) {
        cached ?: readOrCreate(File(context.noBackupFilesDir, FILE_NAME))?.also { cached = it }
    }

    private fun readOrCreate(file: File): String? = try {
        file.takeIf { it.exists() }?.readText()?.trim()?.takeIf { KEY.matches(it) } ?: run {
            val key = UUID.randomUUID().toString()
            val temporary = File(file.parentFile, "$FILE_NAME.tmp")
            temporary.writeText(key)
            if (!temporary.renameTo(file)) throw IOException("rename failed")
            key
        }
    } catch (error: IOException) {
        Log.w(TAG, "The tap key can't be stored: ${error.javaClass.simpleName}")
        null
    }
}
