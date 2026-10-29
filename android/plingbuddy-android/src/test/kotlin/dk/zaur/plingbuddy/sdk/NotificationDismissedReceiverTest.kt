package dk.zaur.plingbuddy.sdk

import android.app.Application
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Looper
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/*
 * The receiver runs as Android would run it, through the SDK's manifest and goAsync(), and
 * reports on the real nativeReportExecutor. There's no accepted installation, so it only queues
 * and never reaches the network.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class NotificationDismissedReceiverTest {
    private lateinit var application: Application
    private lateinit var queue: EventQueue

    private val notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        queue = EventQueue(application)
    }

    @Test
    fun manifest_declaresTheReceiverUnexported() {
        val receiver = application.packageManager.getReceiverInfo(
            ComponentName(application, NotificationDismissedReceiver::class.java),
            0,
        )

        assertFalse(receiver.exported)
    }

    @Test
    fun broadcast_queuesADismissedEvent() {
        application.sendBroadcast(dismissIntent(notificationId))
        waitForReports()

        val queued = queue.pending().single()
        assertEquals("dismissed", queued.event.getString("event_type"))
        assertEquals(notificationId, queued.event.getString("notification_id"))
    }

    @Test
    fun broadcast_forAnIdThatIsntAUuid_queuesNothing() {
        application.sendBroadcast(dismissIntent("id-1"))
        waitForReports()

        assertTrue(queue.pending().isEmpty())
    }

    @Test
    fun aPostedNotificationsDeleteIntent_endsInADismissedEvent() {
        val notificationManager = application.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        shadowOf(notificationManager).setNotificationsEnabled(true)
        NotificationDisplayer(application, SeenNotificationIds(application), { null })
            .show(PushMessage(notificationId = notificationId, title = "Hello", body = "World", imageUrl = null))

        notificationManager.activeNotifications.single().notification.deleteIntent.send()
        waitForReports()

        assertEquals(listOf("dismissed"), queue.pending().map { it.event.getString("event_type") })
    }

    @Test
    fun dismissedEvent_isNullWithoutANotificationId() {
        assertNull(dismissedEvent(Intent(), 0))
    }

    private fun dismissIntent(id: String) =
        Intent(application, NotificationDismissedReceiver::class.java).putExtra(EXTRA_NOTIFICATION_ID, id)

    /** Delivers the broadcast, then waits for everything handed to the report thread so far. */
    private fun waitForReports() {
        shadowOf(Looper.getMainLooper()).idle()
        val marker = FutureTask {}
        nativeReportExecutor.execute(marker)
        marker.get(5, TimeUnit.SECONDS)
    }
}
