package dk.zaur.plingbuddy.sdk

import android.app.Application
import dk.zaur.plingbuddy.sdk.conformance.FakeBackend
import dk.zaur.plingbuddy.sdk.conformance.FakePlatform
import dk.zaur.plingbuddy.sdk.conformance.Placeholders
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import org.json.JSONArray
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlin.test.assertEquals
import kotlin.test.assertFalse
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

    @Test
    fun aTokenAskedForBeforeTheScopeChangesIsNeverSentToTheNewScope() {
        val application: Application = RuntimeEnvironment.getApplication()
        val scheduler = TestCoroutineScheduler()
        val clock = { scheduler.currentTime }
        val queue = EventQueue(application, clock = clock)
        val reporter = ErrorReporter { it.run() }
        val store = StateStore(stateFile(application), queue, { "device-a" }, reporter)
        val backend = FakeBackend()
        val scope = CoroutineScope(StandardTestDispatcher(scheduler) + SupervisorJob())
        val brain = Brain(store, queue, FakePlatform(null), BackendClient(backend, clock), reporter, scope, clock)
        val lateToken = CompletableDeferred<String?>()

        brain.initialize(Configuration(applicationId = "app-1", identityTokenProvider = IdentityTokenProvider { lateToken.await() }), "user-1", null, null)
        scheduler.runCurrent()
        // The provider is still getting app-1's token when the app moves to app-2, with the same user.
        brain.initialize(Configuration(applicationId = "app-2", identityTokenProvider = IdentityTokenProvider { null }), "user-1", null, null)
        lateToken.complete("token-for-app-1")
        scheduler.runCurrent()

        val newScopePuts = backend.requests.filter { it.kind == "put" && it.body.getString("application_id") == "app-2" }
        assertTrue(newScopePuts.isNotEmpty(), "the new scope was synced")
        assertTrue(
            newScopePuts.none { request -> request.headers.values.any { "token-for-app-1" in it } },
            "app-1's token never goes to app-2",
        )
    }

    @Test
    fun aProviderThatFailsIsReportedByItsTypeOnly_andTheRequestGoesWithoutAToken() {
        val application: Application = RuntimeEnvironment.getApplication()
        val scheduler = TestCoroutineScheduler()
        val clock = { scheduler.currentTime }
        val queue = EventQueue(application, clock = clock)
        val reported = mutableListOf<PlingBuddyError>()
        val reporter = ErrorReporter { it.run() }.apply { listener = { reported += it } }
        val store = StateStore(stateFile(application), queue, { "device-a" }, reporter)
        val backend = FakeBackend()
        val scope = CoroutineScope(StandardTestDispatcher(scheduler) + SupervisorJob())
        val brain = Brain(store, queue, FakePlatform(null), BackendClient(backend, clock), reporter, scope, clock)
        val failing = IdentityTokenProvider { throw IllegalStateException("Authorization: Bearer app-session-secret") }

        brain.initialize(Configuration(applicationId = "app-1", identityTokenProvider = failing), "user-1", null, null)
        scheduler.runCurrent()

        val error = reported.single { it.code == "identity_setup_error" }
        assertTrue("IllegalStateException" in error.message, "the app can tell what failed")
        assertTrue(reported.none { "app-session-secret" in it.message }, "but not what it carried")
        assertTrue(backend.requests.single { it.kind == "put" }.headers.keys.none { it.equals("Authorization", ignoreCase = true) })
    }

    @Test
    fun aLoginFromAnotherThreadWhileInitializeLoadsTheStateWaitsForItAndIsApplied() {
        val application: Application = RuntimeEnvironment.getApplication()
        val scheduler = TestCoroutineScheduler()
        val clock = { scheduler.currentTime }
        val queue = EventQueue(application, clock = clock)
        val reporter = ErrorReporter { it.run() }
        val loading = CountDownLatch(1)
        val release = CountDownLatch(1)
        val firstLoad = AtomicBoolean(true)
        // The first load stops in the middle, as a slow disk would, until the test lets it go on.
        val store = StateStore(stateFile(application), queue, { "device-a" }, reporter) {
            if (firstLoad.getAndSet(false)) {
                loading.countDown()
                release.await(5, TimeUnit.SECONDS)
            }
            true
        }
        val scope = CoroutineScope(StandardTestDispatcher(scheduler) + SupervisorJob())
        val brain = Brain(store, queue, FakePlatform(null), BackendClient(FakeBackend(), clock), reporter, scope, clock)

        val initializing = thread { brain.initialize(Configuration(applicationId = "app-1"), null, null, null) }
        loading.await(5, TimeUnit.SECONDS)
        val loginStarted = CountDownLatch(1)
        val loggingIn = thread {
            loginStarted.countDown()
            brain.login("user-2", null)
        }
        // The window starts when the login does, so a slow thread start can't pass for a wait on the lock.
        loginStarted.await(5, TimeUnit.SECONDS)
        loggingIn.join(300)
        val loginWaited = loggingIn.isAlive
        release.countDown()
        initializing.join(5_000)
        loggingIn.join(5_000)

        assertTrue(loginWaited, "the login waits while initialize is still loading the state")
        assertFalse(loggingIn.isAlive)
        assertEquals("user-2", store.read { it.externalId }, "and is applied once it's loaded, not lost")
    }

    @Test
    fun aProviderThatFailsAfterAnIdentityRefusalIsAskedAgainLater_notTreatedAsASetupError() {
        val application: Application = RuntimeEnvironment.getApplication()
        val scheduler = TestCoroutineScheduler()
        val clock = { scheduler.currentTime }
        val queue = EventQueue(application, clock = clock)
        val reported = mutableListOf<PlingBuddyError>()
        val reporter = ErrorReporter { it.run() }.apply { listener = { reported += it } }
        val store = StateStore(stateFile(application), queue, { "device-a" }, reporter)
        val backend = FakeBackend()
        backend.addAnswers(
            JSONArray("""[{"request": "put", "status": 401, "body": {"error": "Expired.", "error_code": "identity_token_expired"}}]"""),
            Placeholders(),
        )
        val scope = CoroutineScope(StandardTestDispatcher(scheduler) + SupervisorJob())
        val brain = Brain(store, queue, FakePlatform(null), BackendClient(backend, clock), reporter, scope, clock)
        // The app's backend is unreachable for the refresh after the first token, then back.
        val answers = ArrayDeque(listOf<() -> String>({ "token-a" }, { throw IOException("offline") }, { "token-b" }))
        val provider = IdentityTokenProvider { answers.removeFirst()() }

        brain.initialize(Configuration(applicationId = "app-1", identityTokenProvider = provider), "user-1", null, null)
        scheduler.runCurrent()
        scheduler.advanceTimeBy(30_001)
        scheduler.runCurrent()

        val puts = backend.requests.filter { it.kind == "put" }
        assertEquals(listOf("Bearer token-a", "Bearer token-b"), puts.map { it.headers["Authorization"] }, "the catch-up asks again and sends")
        assertTrue(reported.none { "gave no token" in it.message }, "a failure isn't a missing token")
    }
}
