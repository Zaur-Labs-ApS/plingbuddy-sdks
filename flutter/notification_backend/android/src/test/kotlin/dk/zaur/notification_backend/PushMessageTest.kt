package dk.zaur.notification_backend

import android.os.Bundle
import com.google.firebase.messaging.RemoteMessage
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.test.assertEquals

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class PushMessageTest {
    @Test
    fun from_readsTheBackendsDataKeys() {
        val message = dataMessage(
            "notification_id" to "id-1",
            "title" to "Hello",
            "body" to "World",
            "image" to "https://example.com/picture.png",
        )

        assertEquals(
            PushMessage(
                notificationId = "id-1",
                title = "Hello",
                body = "World",
                imageUrl = "https://example.com/picture.png",
            ),
            PushMessage.from(message),
        )
    }

    @Test
    fun from_treatsBlankValuesAsMissing() {
        val message = dataMessage("notification_id" to " ", "title" to "", "body" to "World")

        assertEquals(
            PushMessage(notificationId = null, title = null, body = "World", imageUrl = null),
            PushMessage.from(message),
        )
    }

    @Test
    fun from_isEmptyForADataMessageWithoutKnownKeys() {
        val message = dataMessage("something" to "else")

        assertEquals(PushMessage(null, null, null, null), PushMessage.from(message))
    }

    @Test
    fun from_fallsBackToTheNotificationBlock() {
        val message = notificationMessage(
            Bundle().apply {
                putString("gcm.n.title", "Console title")
                putString("gcm.n.body", "Console body")
                putString("gcm.n.image", "https://example.com/console.png")
            },
        )

        assertEquals(
            PushMessage(
                notificationId = null,
                title = "Console title",
                body = "Console body",
                imageUrl = "https://example.com/console.png",
            ),
            PushMessage.from(message),
        )
    }

    @Test
    fun from_prefersDataOverTheNotificationBlock() {
        val message = notificationMessage(
            Bundle().apply {
                putString("gcm.n.title", "Console title")
                putString("title", "Data title")
            },
        )

        assertEquals("Data title", PushMessage.from(message).title)
    }

    /** A message as FCM delivers one with a `notification` block; `gcm.n.e` marks that block. */
    private fun notificationMessage(bundle: Bundle): RemoteMessage =
        RemoteMessage(bundle.apply { putString("gcm.n.e", "1") })

    private fun dataMessage(vararg data: Pair<String, String>): RemoteMessage =
        RemoteMessage.Builder("sender@fcm.googleapis.com").setData(mapOf(*data)).build()
}
