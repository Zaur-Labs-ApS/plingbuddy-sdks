package dk.zaur.notification_backend

import android.app.ActivityManager
import android.app.ActivityManager.RunningAppProcessInfo
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Process
import com.google.firebase.messaging.RemoteMessage
import org.json.JSONArray
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.io.IOException
import java.util.concurrent.Executor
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
    private lateinit var queue: EventQueue
    private lateinit var sharedStateStore: SharedStateStore
    private lateinit var transport: FakeTransport
    private var imageLoader = ImageLoader { null }

    private val notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"
    private val state = SharedState("application-id", "https://example.com/push/", "subscription-id")

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        notificationManager = application.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        shadowOf(notificationManager).setNotificationsEnabled(true)
        queue = EventQueue(application)
        sharedStateStore = SharedStateStore(application)
        transport = FakeTransport()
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

    // MARK: - Events

    @Test
    fun handleMessage_reportsReceivedAndDisplayedInOneRequest() {
        sharedStateStore.write(state)

        handle(message("notification_id" to notificationId, "body" to "World"))

        assertEquals(listOf(listOf("received", "displayed")), transport.eventTypes)
        val (url, body) = transport.requests.single()
        assertEquals("https://example.com/push/sdk/v1/events/notifications/", url.toString())
        val events = body.getJSONArray("events")
        assertEquals(notificationId, events.getJSONObject(0).getString("notification_id"))
        assertEquals(notificationId, events.getJSONObject(1).getString("notification_id"))
        assertTrue(queue.pending().isEmpty())
    }

    @Test
    fun handleMessage_reportsSuppressedWhenNotificationsAreOff() {
        sharedStateStore.write(state)
        shadowOf(notificationManager).setNotificationsEnabled(false)

        handle(message("notification_id" to notificationId, "body" to "World"))

        assertEquals(listOf(listOf("received", "suppressed")), transport.eventTypes)
        assertEquals("permission_denied", sentEvents().getJSONObject(1).getString("reason"))
    }

    @Test
    fun handleMessage_reportsSuppressedWhenTheChannelIsOff() {
        sharedStateStore.write(state)
        ensureNotificationChannel(application)
        notificationManager.getNotificationChannel(NOTIFICATION_CHANNEL_ID).importance =
            NotificationManager.IMPORTANCE_NONE

        handle(message("notification_id" to notificationId, "body" to "World"))

        assertEquals(listOf(listOf("received", "suppressed")), transport.eventTypes)
        assertEquals("channel_disabled", sentEvents().getJSONObject(1).getString("reason"))
    }

    @Test
    fun handleMessage_reportsOnlyReceivedForADuplicate() {
        sharedStateStore.write(state)
        handle(message("notification_id" to notificationId, "body" to "World"))

        handle(message("notification_id" to notificationId, "body" to "World"))

        assertEquals(listOf(listOf("received", "displayed"), listOf("received")), transport.eventTypes)
    }

    @Test
    fun handleMessage_queuesReceivedBeforeTheNotificationIsShown() {
        sharedStateStore.write(state)
        var queuedWhileLoading = emptyList<String>()
        imageLoader = ImageLoader {
            queuedWhileLoading = queue.pending().map { it.event.getString("event_type") }
            null
        }

        handle(message("notification_id" to notificationId, "body" to "World", "image" to "https://example.com/a.png"))

        assertEquals(listOf("received"), queuedWhileLoading)
        assertTrue(transport.requests.isNotEmpty())
    }

    @Test
    fun handleMessage_sendsOffTheCallingThread_afterTheNotificationIsPosted() {
        sharedStateStore.write(state)
        val sends = mutableListOf<Runnable>()

        handle(message("notification_id" to notificationId, "body" to "World")) { sends.add(it) }

        assertEquals(1, notificationManager.activeNotifications.size)
        assertTrue(transport.requests.isEmpty())
        assertEquals(2, queue.pending().size)
        sends.single().run()
        assertEquals(listOf(listOf("received", "displayed")), transport.eventTypes)
    }

    @Test
    fun handleMessage_keepsTheEventsWhenTheyCantBeSent() {
        sharedStateStore.write(state)
        transport.error = IOException("Connection refused")

        handle(message("notification_id" to notificationId, "body" to "World"))

        // Sorted, not a set, so a duplicate still fails: events queued in the same millisecond have no order.
        assertEquals(listOf("displayed", "received"), queue.pending().map { it.event.getString("event_type") }.sorted())
        assertEquals(listOf("subscription-id", "subscription-id"), queue.pending().map { it.subscriptionId })
        assertEquals(1, notificationManager.activeNotifications.size)
    }

    @Test
    fun handleMessage_withoutASharedSubscription_onlyQueuesTheEvents() {
        handle(message("notification_id" to notificationId, "body" to "World"))

        assertTrue(transport.requests.isEmpty())
        assertEquals(listOf(null, null), queue.pending().map { it.subscriptionId })
    }

    @Test
    fun handleMessage_hidesItInTheForegroundWhenTheAppChoseThat() {
        NotificationSettingsStore(application).setShowInForeground(false)
        val activityManager = application.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val process = RunningAppProcessInfo().apply {
            pid = Process.myPid()
            importance = RunningAppProcessInfo.IMPORTANCE_FOREGROUND
        }
        shadowOf(activityManager).setProcesses(listOf(process))

        val handled = NotificationBackendMessaging.handleMessage(
            application,
            message("notification_id" to notificationId, "body" to "World"),
        )

        assertTrue(handled)
        assertTrue(notificationManager.activeNotifications.isEmpty())
        val queued = queue.pending().map { it.event }
        assertEquals(listOf("received", "suppressed"), queued.map { it.getString("event_type") }.sorted())
        assertEquals("foreground", queued.single { it.getString("event_type") == "suppressed" }.getString("reason"))
    }

    @Test
    fun handleMessage_showsButDoesntReportAnIdThatIsntAUuid() {
        sharedStateStore.write(state)

        val handled = handle(message("notification_id" to "id-1", "body" to "World"))

        assertTrue(handled)
        assertEquals(1, notificationManager.activeNotifications.size)
        assertTrue(transport.requests.isEmpty())
        assertTrue(queue.pending().isEmpty())
    }

    @Test
    fun handleMessage_reportsNothingForAnotherSendersMessage() {
        sharedStateStore.write(state)

        handle(message("title" to "Hello", "body" to "World"))

        assertTrue(transport.requests.isEmpty())
        assertTrue(queue.pending().isEmpty())
    }

    private fun handle(message: RemoteMessage, sendExecutor: Executor = Executor { it.run() }): Boolean =
        NotificationBackendMessaging.handleMessage(
            message,
            NotificationDisplayer(application, SeenNotificationIds(application), imageLoader),
            EventReporter(queue, sharedStateStore, EventSender(transport)),
            sendExecutor,
        )

    private fun sentEvents(): JSONArray = transport.requests.single().second.getJSONArray("events")

    private fun message(vararg data: Pair<String, String>): RemoteMessage =
        RemoteMessage.Builder("sender@fcm.googleapis.com").setData(mapOf(*data)).build()
}
