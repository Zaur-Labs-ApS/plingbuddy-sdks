package dk.zaur.plingbuddy.sdk

import android.app.Application
import android.util.Log
import org.json.JSONObject
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog
import java.io.IOException
import java.util.TimeZone
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class EventSenderTest {
    private lateinit var application: Application
    private lateinit var transport: FakeTransport
    private lateinit var queue: EventQueue
    private var credentials: EventCredentials? = null
    private lateinit var reporter: EventReporter

    private val state = EventCredentials("application-id", "https://example.com/push/", "installation-id", "installation-secret")
    private val received = JSONObject()
        .put("notification_id", "notification-id")
        .put("event_type", "received")
        .put("occurred_at", "2026-10-07T11:30:00.000+02:00")

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        transport = FakeTransport()
        queue = EventQueue(application)
        reporter = EventReporter(queue, { credentials }, EventSender(transport))
    }

    // MARK: - EventSender

    @Test
    fun send_postsTheBatchUnderTheBaseUrl() {
        EventSender(transport).send(state, EventEndpoint.NOTIFICATIONS, listOf(received))

        val (url, body) = transport.requests.single()
        assertEquals("https://example.com/push/sdk/v1/events/notifications/", url.toString())
        assertEquals("application-id", body.getString("application_id"))
        assertEquals("installation-id", body.getString("installation_id"))
        assertEquals("installation-secret", body.getString("installation_secret"))
        assertEquals("received", body.getJSONArray("events").getJSONObject(0).getString("event_type"))
    }

    @Test
    fun send_isSentOnAny2xx_likeTheRetryingSender() {
        for (status in listOf(200, 201, 202, 204)) {
            transport.status = status

            assertEquals(SendOutcome.SENT, EventSender(transport).send(state, EventEndpoint.DEVICES, listOf(received)))
        }
    }

    @Test
    fun send_isRejectedOn400() {
        transport.status = 400

        assertEquals(SendOutcome.REJECTED, EventSender(transport).send(state, EventEndpoint.DEVICES, listOf(received)))
    }

    @Test
    fun send_isKeptWhenRateLimited_soNoEventIsDropped() {
        transport.status = 429

        assertEquals(SendOutcome.KEPT, EventSender(transport).send(state, EventEndpoint.DEVICES, listOf(received)))
    }

    @Test
    fun send_isKeptOn5xxAndOtherStatuses() {
        for (status in listOf(500, 502, 503, 404, 302)) {
            transport.status = status

            assertEquals(SendOutcome.KEPT, EventSender(transport).send(state, EventEndpoint.DEVICES, listOf(received)))
        }
    }

    @Test
    fun send_isKeptWhenTheBackendCantBeReached_andLogsWhy() {
        transport.error = IOException("CLEARTEXT communication to 192.168.1.2 not permitted")

        assertEquals(SendOutcome.KEPT, EventSender(transport).send(state, EventEndpoint.DEVICES, listOf(received)))
        val log = ShadowLog.getLogsForTag("plingbuddy").single()
        assertEquals(Log.INFO, log.type)
        assertTrue(log.msg.contains("CLEARTEXT communication to 192.168.1.2 not permitted"))
    }

    @Test
    fun send_isKeptWhenTheTransportFailsUnexpectedly() {
        val transport = EventTransport { _, _ -> throw ClassCastException("Not an HttpURLConnection") }

        assertEquals(SendOutcome.KEPT, EventSender(transport).send(state, EventEndpoint.DEVICES, listOf(received)))
    }

    // MARK: - EventReporter

    @Test
    fun report_sendsTheEventAndRemovesItWhenStored() {
        credentials = state

        reporter.report(EventEndpoint.NOTIFICATIONS, received)

        assertEquals(1, transport.requests.size)
        assertTrue(queue.pending().isEmpty())
    }

    @Test
    fun report_removesTheEventWhenRefused() {
        credentials = state
        transport.status = 400

        reporter.report(EventEndpoint.NOTIFICATIONS, received)

        assertTrue(queue.pending().isEmpty())
    }

    @Test
    fun report_keepsTheEventStampedWithTheInstallationWhenNotStored() {
        credentials = state
        transport.error = IOException("Connection refused")

        reporter.report(EventEndpoint.NOTIFICATIONS, received)

        val queued = queue.pending().single()
        assertEquals("installation-id", queued.installationId)
        assertEquals("received", queued.event.getString("event_type"))
    }

    @Test
    fun report_whileADeletionIsPending_onlyQueuesTheEvent_stampedWithTheInstallation() {
        credentials = state.copy(deletionPending = true)

        reporter.report(EventEndpoint.NOTIFICATIONS, received)

        assertTrue(transport.requests.isEmpty(), "nothing may reach the backend under it after the delete")
        assertEquals("installation-id", queue.pending().single().installationId, "so it's removed unsent once the installation is deleted")
    }

    @Test
    fun report_withoutAnAcceptedInstallation_onlyQueuesTheEvent() {
        reporter.report(EventEndpoint.NOTIFICATIONS, received)

        assertTrue(transport.requests.isEmpty())
        assertEquals(null, queue.pending().single().installationId)
    }

    @Test
    fun reportInBackground_reportsOnTheExecutorThenCallsDone() {
        credentials = state
        val tasks = mutableListOf<Runnable>()
        var done = false

        reporter.reportInBackground(EventEndpoint.NOTIFICATIONS, received, { task -> tasks.add(task) }) { done = true }

        assertTrue(transport.requests.isEmpty())
        assertFalse(done)
        tasks.single().run()
        assertEquals(1, transport.requests.size)
        assertTrue(done)
    }

    @Test
    fun reportInBackground_callsDoneAndDoesntThrowWhenReportingFails() {
        // The dismiss receiver finishes its broadcast in done, so it must run on every path.
        var done = false

        EventReporter(queue, { throw IllegalStateException("broken") }, EventSender(transport))
            .reportInBackground(EventEndpoint.NOTIFICATIONS, received, { task -> task.run() }) { done = true }

        assertTrue(done)
    }

    @Test
    fun batch_sendInBackground_sendsOnTheExecutor() {
        credentials = state
        val tasks = mutableListOf<Runnable>()
        val batch = reporter.startBatch(EventEndpoint.NOTIFICATIONS).apply { add(received) }

        batch.sendInBackground { task -> tasks.add(task) }

        assertTrue(transport.requests.isEmpty())
        tasks.single().run()
        assertEquals(1, transport.requests.size)
        assertTrue(queue.pending().isEmpty())
    }

    // MARK: - EventBatch

    @Test
    fun batch_queuesEachEventWhenAddedAndSendsThemInOneRequest() {
        credentials = state
        val displayed = JSONObject(received.toString()).put("event_type", "displayed")
        val batch = reporter.startBatch(EventEndpoint.NOTIFICATIONS)

        batch.add(received)
        batch.add(displayed)

        assertEquals(2, queue.pending().size)
        assertTrue(transport.requests.isEmpty())

        batch.send()

        assertEquals(listOf(listOf("received", "displayed")), transport.eventTypes)
        assertTrue(queue.pending().isEmpty())
    }

    @Test
    fun batch_keepsEveryEventWhenNotStored() {
        credentials = state
        transport.status = 503
        val batch = reporter.startBatch(EventEndpoint.NOTIFICATIONS)
        batch.add(received)
        batch.add(JSONObject(received.toString()).put("event_type", "displayed"))

        batch.send()

        assertEquals(listOf("installation-id", "installation-id"), queue.pending().map { it.installationId })
    }

    @Test
    fun batch_usesTheInstallationAcceptedWhenItStarted() {
        credentials = state
        val batch = reporter.startBatch(EventEndpoint.NOTIFICATIONS)
        credentials = state.copy(installationId = "other-installation-id")
        transport.status = 503

        batch.add(received)
        batch.send()

        assertEquals("installation-id", transport.requests.single().second.getString("installation_id"))
        assertEquals("installation-id", queue.pending().single().installationId)
    }

    @Test
    fun batch_withoutEvents_sendsNothing() {
        credentials = state

        reporter.startBatch(EventEndpoint.NOTIFICATIONS).send()

        assertTrue(transport.requests.isEmpty())
    }

    // MARK: - occurredAt

    @Test
    fun occurredAt_hasMillisecondsAndTheTimeZonesOffset() {
        val millis = 1_791_365_400_123L // 2026-10-07T09:30:00.123Z

        assertEquals("2026-10-07T11:30:00.123+02:00", occurredAt(millis, TimeZone.getTimeZone("Europe/Copenhagen")))
        assertEquals("2026-10-07T09:30:00.123Z", occurredAt(millis, TimeZone.getTimeZone("UTC")))
        assertEquals("2026-10-07T06:00:00.123-03:30", occurredAt(millis, TimeZone.getTimeZone("GMT-03:30")))
        assertEquals("2026-10-07T15:00:00.123+05:30", occurredAt(millis, TimeZone.getTimeZone("GMT+05:30")))
    }
}
