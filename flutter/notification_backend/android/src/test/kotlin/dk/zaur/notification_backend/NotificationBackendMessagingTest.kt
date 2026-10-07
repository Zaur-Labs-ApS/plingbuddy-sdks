package dk.zaur.notification_backend

import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import com.google.firebase.messaging.RemoteMessage
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/*
 * The messaging service and the public helper, end to end down to Robolectric's NotificationManager.
 * The plugin's manifest is merged into the test app's, so the service is declared here like in a
 * host app.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class NotificationBackendMessagingTest {
    private lateinit var application: Application
    private lateinit var notificationManager: NotificationManager

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        notificationManager = application.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        shadowOf(notificationManager).setNotificationsEnabled(true)
    }

    @Test
    fun manifest_routesFcmMessagesToTheService() {
        // firebase-messaging declares a fallback service at priority -500; ours must win over it.
        val service = application.packageManager.resolveService(
            Intent("com.google.firebase.MESSAGING_EVENT").setPackage(application.packageName),
            0,
        )!!.serviceInfo

        assertEquals(NotificationBackendMessagingService::class.java.name, service.name)
        assertFalse(service.exported)
    }

    @Test
    fun service_showsAReceivedMessage() {
        val service = Robolectric.setupService(NotificationBackendMessagingService::class.java)

        service.onMessageReceived(message("notification_id" to "id-1", "title" to "Hello", "body" to "World"))

        val posted = notificationManager.activeNotifications.single()
        assertEquals("id-1", posted.tag)
        assertEquals("Hello", posted.notification.extras.getCharSequence(Notification.EXTRA_TITLE).toString())
    }

    @Test
    fun handleMessage_isTrueWhenItShowsTheMessage() {
        val handled = NotificationBackendMessaging.handleMessage(
            application,
            message("notification_id" to "id-1", "body" to "World"),
        )

        assertTrue(handled)
        assertEquals(1, notificationManager.activeNotifications.size)
    }

    @Test
    fun handleMessage_isTrueWhenNotificationsAreOff() {
        shadowOf(notificationManager).setNotificationsEnabled(false)

        val handled = NotificationBackendMessaging.handleMessage(
            application,
            message("notification_id" to "id-1", "body" to "World"),
        )

        assertTrue(handled)
        assertTrue(notificationManager.activeNotifications.isEmpty())
    }

    @Test
    fun handleMessage_isTrueForADuplicate() {
        NotificationBackendMessaging.handleMessage(application, message("notification_id" to "id-1", "body" to "World"))

        val handled = NotificationBackendMessaging.handleMessage(
            application,
            message("notification_id" to "id-1", "body" to "World"),
        )

        assertTrue(handled)
        assertEquals(1, notificationManager.activeNotifications.size)
    }

    @Test
    fun handleMessage_leavesAMessageWithoutTitleOrBodyToTheApp() {
        val handled = NotificationBackendMessaging.handleMessage(
            application,
            message("notification_id" to "id-1", "action" to "sync"),
        )

        assertFalse(handled)
        assertTrue(notificationManager.activeNotifications.isEmpty())
    }

    @Test
    fun handleMessage_leavesAnotherSendersMessageToTheApp() {
        val handled = NotificationBackendMessaging.handleMessage(application, message("title" to "Hello", "body" to "World"))

        assertFalse(handled)
        assertTrue(notificationManager.activeNotifications.isEmpty())
    }

    private fun message(vararg data: Pair<String, String>): RemoteMessage =
        RemoteMessage.Builder("sender@fcm.googleapis.com").setData(mapOf(*data)).build()
}
