package dk.zaur.plingbuddy.sdk

import android.app.Application
import dk.zaur.plingbuddy.sdk.conformance.FakeBackend
import dk.zaur.plingbuddy.sdk.conformance.FakePlatform
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class BrainTest {
    @Test
    fun callsBeforeTheFirstUnlockKeepTheInstallationAndAreReplayedInOrderOnUnlock() {
        val application: Application = RuntimeEnvironment.getApplication()
        val scheduler = TestCoroutineScheduler()
        val clock = { scheduler.currentTime }
        val queue = EventQueue(application, clock = clock)
        val reporter = ErrorReporter { it.run() }
        val stored = StateStore(stateFile(application), queue, { "device-a" }, reporter).run {
            load()
            updateInScope("app-1", PlingBuddy.PRODUCTION_URL) { it.installationId }!!
        }
        // Before the first unlock, credential-encrypted storage reads as empty.
        var unlocked = false
        val store = StateStore(stateFile(application), queue, { "device-a" }, reporter) { unlocked }
        val backend = FakeBackend()
        val scope = CoroutineScope(StandardTestDispatcher(scheduler) + SupervisorJob())
        val brain = Brain(store, queue, FakePlatform(null), BackendClient(backend, clock), reporter, scope, clock)

        brain.initialize(Configuration(applicationId = "app-1"), "user-1", null, null)
        brain.login("user-2", null)
        // An app that reuses its map: what it passed is what's replayed.
        val tags = mutableMapOf<String, Any?>("plan" to "pro")
        brain.setTags(tags)
        tags.clear()
        scheduler.runCurrent()
        assertTrue(backend.requests.isEmpty(), "nothing is sent while the state can't be read")

        unlocked = true
        brain.storageBecameAvailable()
        scheduler.runCurrent()

        val put = backend.requests.single { it.kind == "put" }
        assertTrue(stored in put.url, "the stored installation is kept, not replaced by a new one")
        assertEquals("user-2", put.body.getString("external_id"), "the login after the launch isn't lost")
        assertEquals("pro", put.body.getJSONObject("recipient").getJSONObject("tags").getString("plan"), "neither is the tag set for the new user")
    }

    @Test
    fun anInvalidInitializeLeavesTheStoredConfigurationAsItWas() {
        val application: Application = RuntimeEnvironment.getApplication()
        val scheduler = TestCoroutineScheduler()
        val clock = { scheduler.currentTime }
        val queue = EventQueue(application, clock = clock)
        val reporter = ErrorReporter { it.run() }
        val store = StateStore(stateFile(application), queue, { "device-a" }, reporter)
        val scope = CoroutineScope(StandardTestDispatcher(scheduler) + SupervisorJob())
        val brain = Brain(store, queue, FakePlatform(null), BackendClient(FakeBackend(), clock), reporter, scope, clock)

        brain.initialize(Configuration(applicationId = "app-1", showNotificationsInForeground = false), null, null, null)
        brain.initialize(Configuration(applicationId = " ", showNotificationsInForeground = null), null, null, null)

        // The messaging service reads the foreground choice from the stored state.
        assertEquals(false, store.read { it.showNotificationsInForeground }, "the ignored call changes nothing")
    }
}
