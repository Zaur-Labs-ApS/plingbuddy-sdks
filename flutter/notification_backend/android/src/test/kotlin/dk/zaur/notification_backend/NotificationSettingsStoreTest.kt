package dk.zaur.notification_backend

import android.app.Application
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class NotificationSettingsStoreTest {
    private lateinit var application: Application
    private lateinit var store: NotificationSettingsStore

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        store = NotificationSettingsStore(application)
    }

    @Test
    fun showInForeground_isNullUntilTheAppChooses() {
        assertNull(store.showInForeground())
    }

    @Test
    fun setShowInForeground_storesTheChoiceForAnotherInstance() {
        assertTrue(store.setShowInForeground(false))
        assertEquals(false, NotificationSettingsStore(application).showInForeground())

        store.setShowInForeground(true)
        assertEquals(true, NotificationSettingsStore(application).showInForeground())
    }

    @Test
    fun setShowInForeground_withNull_removesTheChoice() {
        store.setShowInForeground(false)

        store.setShowInForeground(null)

        assertNull(store.showInForeground())
    }

    @Test
    fun theChoiceSurvivesTheSharedStateBeingRemoved() {
        store.setShowInForeground(false)

        SharedStateStore(application).write(null)

        assertEquals(false, store.showInForeground())
    }
}
