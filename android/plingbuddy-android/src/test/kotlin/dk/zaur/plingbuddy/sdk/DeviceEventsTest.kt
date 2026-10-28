package dk.zaur.plingbuddy.sdk

import android.app.Application
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File
import kotlin.test.assertEquals

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class DeviceEventsTest {
    private lateinit var application: Application
    private lateinit var queue: EventQueue
    private lateinit var deviceEvents: DeviceEvents

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        queue = EventQueue(application)
        val store = StateStore(stateFile(application), queue, { "device-a" }, ErrorReporter { it.run() })
        store.load()
        store.updateInScope("application-id", "https://example.com/") { it }
        deviceEvents = DeviceEvents(store, queue) { 0L }
    }

    @Test
    fun aPermissionChangeThatCouldntBeQueuedIsReportedAtTheNextReading() {
        val queueDirectory = File(application.noBackupFilesDir, "plingbuddy_events")
        queueDirectory.writeText("a file where the queue's directory should be")

        deviceEvents.recordPermission(PermissionStatus.GRANTED)
        queueDirectory.delete()
        deviceEvents.recordPermission(PermissionStatus.GRANTED)

        assertEquals(listOf("permission_granted"), queue.pending().map { it.event.getString("event_type") })
    }
}
