package dk.zaur.notification_backend

import android.graphics.Bitmap
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/*
 * The network download itself isn't run here; the loader's download function is replaced, and its
 * size cap is tested through readAtMost. Native graphics decode real PNGs.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
internal class NotificationImageLoaderTest {
    @Test
    fun parseHttpsUrl_acceptsOnlyHttpsWithAHost() {
        assertEquals(URL("https://example.com/a.png"), parseHttpsUrl("https://example.com/a.png"))
        assertNull(parseHttpsUrl("http://example.com/a.png"))
        assertNull(parseHttpsUrl("file:///sdcard/a.png"))
        assertNull(parseHttpsUrl("https:///a.png"))
        assertNull(parseHttpsUrl("not a url"))
    }

    @Test
    fun load_neverDownloadsAnHttpUrl() {
        val downloaded = mutableListOf<URL>()
        val loader = HttpsImageLoader(download = { url -> downloaded.add(url); png(10, 10) })

        assertNull(loader.load("http://example.com/a.png"))
        assertTrue(downloaded.isEmpty())
    }

    @Test
    fun load_decodesTheDownloadedImage() {
        val loader = HttpsImageLoader(download = { png(100, 50) })

        val image = assertNotNull(loader.load("https://example.com/a.png"))

        assertEquals(100, image.width)
        assertEquals(50, image.height)
    }

    @Test
    fun load_givesUpAtTheDeadline() {
        val release = CountDownLatch(1)
        val loader = HttpsImageLoader(timeoutMillis = 50, download = {
            release.await(5, TimeUnit.SECONDS)
            png(10, 10)
        })

        val startedAt = System.nanoTime()
        val image = loader.load("https://example.com/a.png")
        val elapsedMillis = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startedAt)
        release.countDown()

        assertNull(image)
        assertTrue(elapsedMillis < 2_000, "took $elapsedMillis ms")
    }

    @Test
    fun load_givesUpWhenItsThreadIsInterrupted() {
        val downloadStarted = CountDownLatch(1)
        val release = CountDownLatch(1)
        val loader = HttpsImageLoader(timeoutMillis = 5_000, download = {
            downloadStarted.countDown()
            release.await(5, TimeUnit.SECONDS)
            png(10, 10)
        })
        var image: Bitmap? = null
        var stillInterrupted = false
        val caller = Thread {
            image = loader.load("https://example.com/a.png")
            stillInterrupted = Thread.currentThread().isInterrupted
        }

        caller.start()
        downloadStarted.await(5, TimeUnit.SECONDS)
        caller.interrupt()
        caller.join(5_000)
        release.countDown()

        assertFalse(caller.isAlive)
        assertNull(image)
        assertTrue(stillInterrupted)
    }

    @Test
    fun load_isNullWhenTheDownloadFails() {
        val loader = HttpsImageLoader(download = { throw IOException("offline") })

        assertNull(loader.load("https://example.com/a.png"))
    }

    @Test
    fun load_isNullWhenTheServerRefuses() {
        val loader = HttpsImageLoader(download = { null })

        assertNull(loader.load("https://example.com/a.png"))
    }

    @Test
    fun load_isNullForSomethingThatIsNotAnImage() {
        val loader = HttpsImageLoader(download = { "<html></html>".toByteArray() })

        assertNull(loader.load("https://example.com/a.png"))
    }

    @Test
    fun readAtMost_readsUpToTheLimit() {
        val bytes = ByteArray(20_000) { index -> index.toByte() }

        assertContentEquals(bytes, readAtMost(ByteArrayInputStream(bytes), maxBytes = 20_000))
    }

    @Test
    fun readAtMost_isNullPastTheLimit() {
        assertNull(readAtMost(ByteArrayInputStream(ByteArray(20_001)), maxBytes = 20_000))
    }

    @Test
    fun decodeScaled_shrinksTheLongestSideToTheLimit() {
        val image = assertNotNull(decodeScaled(png(3000, 1500), maxDimension = 1024))

        assertEquals(1024, image.width)
        assertEquals(512, image.height)
    }

    @Test
    fun scaledToFit_keepsTheAspectRatio() {
        val thumbnail = Bitmap.createBitmap(500, 1000, Bitmap.Config.ARGB_8888).scaledToFit(64)

        assertEquals(32, thumbnail.width)
        assertEquals(64, thumbnail.height)
    }

    @Test
    fun decodeScaled_keepsASmallImageAsItIs() {
        val image = assertNotNull(decodeScaled(png(300, 600), maxDimension = 1024))

        assertEquals(300, image.width)
        assertEquals(600, image.height)
    }

    private fun png(width: Int, height: Int): ByteArray {
        val output = ByteArrayOutputStream()
        Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, output)
        return output.toByteArray()
    }
}
