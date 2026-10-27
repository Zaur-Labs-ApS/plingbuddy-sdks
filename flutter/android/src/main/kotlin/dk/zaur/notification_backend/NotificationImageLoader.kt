package dk.zaur.notification_backend

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Log
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.MalformedURLException
import java.net.URL
import java.util.concurrent.ExecutionException
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import javax.net.ssl.HttpsURLConnection
import kotlin.math.max
import kotlin.math.roundToInt

/** Fetches the picture shown in a notification. */
internal fun interface ImageLoader {
    /**
     * Blocks until the picture at [url] is loaded, so don't call it on the main thread.
     *
     * @return The picture, or null if it couldn't be loaded.
     */
    fun load(url: String): Bitmap?
}

/**
 * Downloads notification pictures over https, within [timeoutMillis] in total
 * and at most [maxBytes], and scales them to fit [maxDimension] pixels.
 *
 * Any failure returns null, so the notification is shown without a picture
 * rather than late or not at all: the messaging service only has a short
 * time to handle a push before Android may stop it.
 *
 * @param timeoutMillis The time allowed for the whole download.
 * @param maxBytes The largest picture accepted, in bytes.
 * @param maxDimension The longest side, in pixels, of the returned picture.
 * @param download Fetches the bytes at an https URL, or null if it can't.
 *   Tests replace the real network download.
 */
internal class HttpsImageLoader(
    private val timeoutMillis: Long = DEFAULT_TIMEOUT_MILLIS,
    private val maxBytes: Int = DEFAULT_MAX_BYTES,
    private val maxDimension: Int = DEFAULT_MAX_DIMENSION,
    private val download: (URL) -> ByteArray? = { url -> downloadImage(url, timeoutMillis.toInt(), maxBytes) },
) : ImageLoader {
    override fun load(url: String): Bitmap? {
        val httpsUrl = parseHttpsUrl(url)
        if (httpsUrl == null) {
            Log.w(TAG, "Not showing the notification's image: only https URLs are loaded")
            return null
        }

        // A connection's own timeouts apply per step (DNS isn't covered at all,
        // and a slow server can keep each read just under the read timeout), so
        // the download runs on its own thread and is abandoned at the deadline.
        val task = FutureTask { download(httpsUrl) }
        Thread(task, "notification_backend_image").apply { isDaemon = true }.start()
        val bytes = try {
            task.get(timeoutMillis, TimeUnit.MILLISECONDS)
        } catch (error: TimeoutException) {
            task.cancel(true)
            Log.w(TAG, "Timed out loading the notification's image")
            null
        } catch (error: ExecutionException) {
            Log.w(TAG, "Could not load the notification's image", error.cause)
            null
        } catch (error: InterruptedException) {
            // The messaging service is being stopped; give up on the picture
            // and keep the interrupt for whoever stops it.
            task.cancel(true)
            Thread.currentThread().interrupt()
            null
        } ?: return null

        return decodeScaled(bytes, maxDimension)
    }

    private companion object {
        const val TAG = "notification_backend"
        const val DEFAULT_TIMEOUT_MILLIS = 5_000L
        const val DEFAULT_MAX_BYTES = 5 * 1024 * 1024
        const val DEFAULT_MAX_DIMENSION = 1024
    }
}

/** Returns [url] as a URL if it's a well-formed https URL with a host, otherwise null. */
internal fun parseHttpsUrl(url: String): URL? {
    val parsed = try {
        URL(url)
    } catch (error: MalformedURLException) {
        return null
    }
    return parsed.takeIf { it.protocol == "https" && !it.host.isNullOrEmpty() }
}

/**
 * Downloads [url], an https URL, giving each step [timeoutMillis].
 *
 * @return The body of a 200 answer of at most [maxBytes], otherwise null.
 * @throws IOException If the download fails.
 */
private fun downloadImage(url: URL, timeoutMillis: Int, maxBytes: Int): ByteArray? {
    val connection = url.openConnection() as HttpsURLConnection
    // HttpURLConnection never follows a redirect to another protocol, so an
    // https URL can't be redirected to plain http.
    connection.connectTimeout = timeoutMillis
    connection.readTimeout = timeoutMillis
    try {
        if (connection.responseCode != HttpURLConnection.HTTP_OK) return null
        if (connection.contentLengthLong > maxBytes) return null
        return connection.inputStream.use { input -> readAtMost(input, maxBytes) }
    } finally {
        connection.disconnect()
    }
}

/**
 * Reads all of [input], which the server may send without a Content-Length.
 *
 * @return The bytes read, or null if there are more than [maxBytes].
 */
internal fun readAtMost(input: InputStream, maxBytes: Int): ByteArray? {
    val output = ByteArrayOutputStream()
    val buffer = ByteArray(8 * 1024)
    while (true) {
        val count = input.read(buffer)
        if (count == -1) return output.toByteArray()
        if (output.size() + count > maxBytes) return null
        output.write(buffer, 0, count)
    }
}

/**
 * Decodes [bytes] into a picture whose longest side is at most [maxDimension]
 * pixels. Large pictures are subsampled while decoding, because a 5 MB JPEG
 * can expand to hundreds of MB of pixels.
 *
 * @return The picture, or null if [bytes] isn't an image Android can decode.
 */
internal fun decodeScaled(bytes: ByteArray, maxDimension: Int): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

    var sampleSize = 1
    while (max(bounds.outWidth, bounds.outHeight) / (sampleSize * 2) >= maxDimension) sampleSize *= 2
    val decoded = BitmapFactory.decodeByteArray(
        bytes,
        0,
        bytes.size,
        BitmapFactory.Options().apply { inSampleSize = sampleSize },
    ) ?: return null
    return decoded.scaledToFit(maxDimension)
}

/**
 * Returns this picture scaled down, keeping its aspect ratio, so its longest
 * side is at most [maxDimension] pixels, or the picture itself if it already fits.
 */
internal fun Bitmap.scaledToFit(maxDimension: Int): Bitmap {
    val longestSide = max(width, height)
    if (longestSide <= maxDimension) return this
    val scale = maxDimension.toFloat() / longestSide
    return Bitmap.createScaledBitmap(
        this,
        (width * scale).roundToInt().coerceAtLeast(1),
        (height * scale).roundToInt().coerceAtLeast(1),
        true,
    )
}
