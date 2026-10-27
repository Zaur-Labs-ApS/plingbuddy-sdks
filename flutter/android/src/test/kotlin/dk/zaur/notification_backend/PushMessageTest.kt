package dk.zaur.notification_backend

import android.os.Bundle
import com.google.firebase.messaging.RemoteMessage
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertNull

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
        val message = dataMessage("notification_id" to "id-1", "title" to " ", "body" to "World", "image" to "")

        assertEquals(
            PushMessage(notificationId = "id-1", title = null, body = "World", imageUrl = null),
            PushMessage.from(message),
        )
    }

    @Test
    fun from_leavesAnotherSendersDataMessageAlone() {
        assertNull(PushMessage.from(dataMessage("title" to "Hello", "body" to "World")))
        assertNull(PushMessage.from(dataMessage("notification_id" to " ", "title" to "Hello")))
    }

    @Test
    fun from_leavesANotificationBlockMessageAlone() {
        val message = notificationMessage(
            Bundle().apply {
                putString("gcm.n.title", "Console title")
                putString("gcm.n.body", "Console body")
            },
        )

        assertNull(PushMessage.from(message))
    }

    /** A message as FCM delivers one with a `notification` block; `gcm.n.e` marks that block. */
    private fun notificationMessage(bundle: Bundle): RemoteMessage =
        RemoteMessage(bundle.apply { putString("gcm.n.e", "1") })

    private fun dataMessage(vararg data: Pair<String, String>): RemoteMessage =
        RemoteMessage.Builder("sender@fcm.googleapis.com").setData(mapOf(*data)).build()
}
