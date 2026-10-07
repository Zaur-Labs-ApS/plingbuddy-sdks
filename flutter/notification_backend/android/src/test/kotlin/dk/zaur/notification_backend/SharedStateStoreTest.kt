package dk.zaur.notification_backend

import android.app.Application
import android.content.Context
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
internal class SharedStateStoreTest {
    private lateinit var application: Application

    private val state = SharedState("application-id", "https://example.com/", "subscription-id")

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
    }

    @Test
    fun read_returnsWhatAnotherInstanceWrote() {
        assertTrue(SharedStateStore(application).write(state))

        assertEquals(state, SharedStateStore(application).read())
    }

    @Test
    fun read_isNullWhenNothingWasWritten() {
        assertNull(SharedStateStore(application).read())
    }

    @Test
    fun write_null_removesTheState() {
        val store = SharedStateStore(application)
        store.write(state)

        assertTrue(store.write(null))

        assertNull(store.read())
    }

    @Test
    fun read_isNullWhenTheStateIsIncomplete() {
        application.getSharedPreferences("notification_backend_shared_state", Context.MODE_PRIVATE)
            .edit()
            .putString("application_id", "application-id")
            .putString("base_url", "https://example.com/")
            .commit()

        assertNull(SharedStateStore(application).read())
    }
}
