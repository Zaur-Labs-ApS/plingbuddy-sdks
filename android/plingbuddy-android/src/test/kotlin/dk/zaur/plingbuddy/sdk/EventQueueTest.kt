package dk.zaur.plingbuddy.sdk

import android.app.Application
import org.json.JSONObject
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog
import java.io.File
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class EventQueueTest {
    private lateinit var application: Application
    private lateinit var directory: File
    private var now = 1_760_000_000_000L

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        directory = File(application.noBackupFilesDir, "plingbuddy_events")
    }

    private fun queue(capacity: Int = 1000) = EventQueue(application, capacity = capacity, clock = { now })

    private fun deviceEvent(eventType: String) =
        JSONObject().put("event_type", eventType).put("occurred_at", "2026-10-07T11:30:00.000+02:00")

    private fun eventTypes(events: List<QueuedEvent>) = events.map { it.event.getString("event_type") }

    @Test
    fun pending_returnsWhatAnEarlierInstanceAdded() {
        queue().add(EventEndpoint.DEVICES, "installation-id", deviceEvent("app_launched"))

        val event = queue().pending().single()

        assertEquals(EventEndpoint.DEVICES, event.endpoint)
        assertEquals("installation-id", event.installationId)
        assertEquals("app_launched", event.event.getString("event_type"))
        assertEquals("2026-10-07T11:30:00.000+02:00", event.event.getString("occurred_at"))
    }

    @Test
    fun pending_keepsAMissingInstallation() {
        queue().add(EventEndpoint.NOTIFICATIONS, null, deviceEvent("received"))

        val event = queue().pending().single()

        assertEquals(EventEndpoint.NOTIFICATIONS, event.endpoint)
        assertEquals(null, event.installationId)
    }

    @Test
    fun pending_isOldestFirst() {
        val queue = queue()
        queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("first"))
        now += 1
        queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("second"))
        now += 1
        queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("third"))

        assertEquals(listOf("first", "second", "third"), eventTypes(queue.pending()))
    }

    @Test
    fun add_pastCapacity_dropsTheOldest() {
        val queue = queue(capacity = 2)
        for (eventType in listOf("first", "second", "third")) {
            queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent(eventType))
            now += 1
        }

        assertEquals(listOf("second", "third"), eventTypes(queue.pending()))
    }

    @Test
    fun pending_dropsEventsOlderThan30Days() {
        val queue = queue()
        queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("old"))
        now += TimeUnit.DAYS.toMillis(1)
        queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("recent"))

        now += TimeUnit.DAYS.toMillis(30) - 1

        assertEquals(listOf("recent"), eventTypes(queue.pending()))
        assertEquals(1, directory.listFiles()!!.size)
    }

    @Test
    fun remove_deletesOnlyTheNamedEvents() {
        val queue = queue()
        val sent = assertNotNull(queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("sent")))
        queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("waiting"))

        queue.remove(listOf(sent))

        assertEquals(listOf("waiting"), eventTypes(queue.pending()))
    }

    @Test
    fun remove_ignoresAnEventThatIsAlreadyGone() {
        val queue = queue()
        val sent = assertNotNull(queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("sent")))
        queue.remove(listOf(sent))

        queue.remove(listOf(sent))

        assertTrue(queue.pending().isEmpty())
    }

    @Test
    fun remove_ignoresNamesOutsideTheQueue() {
        val outside = File(application.noBackupFilesDir, "keep.json").apply { writeText("{}") }

        queue().remove(listOf("../keep.json", outside.path))

        assertTrue(outside.exists())
    }

    @Test
    fun pending_deletesUnreadableFiles() {
        val queue = queue()
        queue.add(EventEndpoint.DEVICES, "installation-id", deviceEvent("readable"))
        val notJson = File(directory, "1760000000000-00000000-0000-0000-0000-000000000001.json").apply { writeText("not json") }
        val unknownEndpoint = File(directory, "1760000000000-00000000-0000-0000-0000-000000000002.json")
            .apply { writeText("""{"endpoint": "other", "installation_id": null, "event": {}}""") }
        val notAnEventName = File(directory, "notes.txt").apply { writeText("{}") }

        assertEquals(listOf("readable"), eventTypes(queue.pending()))
        assertFalse(notJson.exists())
        assertFalse(unknownEndpoint.exists())
        assertFalse(notAnEventName.exists())
    }

    @Test
    fun pending_neverLogsTheInstallationIdOfAnUnreadableFile() {
        val installationId = "8f0c3b2e-1d4a-4c6e-9b7a-2f5e8d1c0a93"
        // Cut off mid-write, so it isn't JSON; Android's JSONException repeats its whole input.
        File(directory.apply { mkdirs() }, "1760000000000-00000000-0000-0000-0000-000000000001.json")
            .writeText("""{"endpoint": "devices", "installation_id": "$installationId", "event": {""")

        queue().pending()

        assertTrue(ShadowLog.getLogs().none { log -> installationId in log.msg || installationId in log.throwable?.message.orEmpty() })
    }

    private fun temporaryFile(createdAt: Long) = File(
        directory,
        String.format(java.util.Locale.ROOT, "%013d-0a1b2c3d-0000-4000-8000-000000000000.json.tmp", createdAt),
    ).apply { writeText("{") }

    @Test
    fun pending_deletesStaleTemporaryFilesButKeepsFreshOnes_byTheTimeInTheirName() {
        directory.mkdirs()
        val stale = temporaryFile(now - TimeUnit.MINUTES.toMillis(2))
        val fresh = temporaryFile(now)
        val unnamed = File(directory, "other.json.tmp").apply { writeText("{") }

        assertTrue(queue().pending().isEmpty())
        assertFalse(stale.exists())
        assertTrue(fresh.exists())
        assertFalse(unnamed.exists())
    }

    @Test
    fun add_returnsNullForAnEventJsonCantHold() {
        val queue = queue()

        assertNull(queue.add(EventEndpoint.DEVICES, "installation-id", JSONObject(mapOf("value" to Double.NaN))))
        assertTrue(queue.pending().isEmpty())
        assertTrue(directory.listFiles().orEmpty().isEmpty())
    }

    @Test
    fun add_returnsNullWhenTheDirectoryCantBeCreated() {
        directory.parentFile!!.mkdirs()
        directory.writeText("a file where the directory should be")

        assertNull(queue().add(EventEndpoint.DEVICES, "installation-id", deviceEvent("app_launched")))
    }

    @Test
    fun pending_isEmptyBeforeAnythingWasAdded() {
        assertTrue(queue().pending().isEmpty())
    }
}
