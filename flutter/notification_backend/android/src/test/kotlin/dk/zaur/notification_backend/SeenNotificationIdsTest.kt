package dk.zaur.notification_backend

import android.app.Application
import android.content.Context
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import kotlin.test.assertFalse
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class SeenNotificationIdsTest {
    private lateinit var application: Application

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
    }

    @Test
    fun add_isTrueOnlyTheFirstTime() {
        val seenIds = SeenNotificationIds(application)

        assertTrue(seenIds.add("id-1"))
        assertFalse(seenIds.add("id-1"))
        assertTrue(seenIds.add("id-2"))
    }

    @Test
    fun add_forgetsTheOldestIdPastCapacity() {
        val seenIds = SeenNotificationIds(application, capacity = 2)
        seenIds.add("id-1")
        seenIds.add("id-2")
        seenIds.add("id-3")

        assertFalse(seenIds.add("id-3"))
        assertFalse(seenIds.add("id-2"))
        assertTrue(seenIds.add("id-1"))
    }

    @Test
    fun add_startsOverWhenTheStoredIdsAreUnreadable() {
        application.getSharedPreferences("notification_backend_seen_notifications", Context.MODE_PRIVATE)
            .edit().putString("ids", "not json").commit()

        assertTrue(SeenNotificationIds(application).add("id-1"))
    }
}
