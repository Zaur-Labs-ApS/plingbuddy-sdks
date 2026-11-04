package dk.zaur.plingbuddy.sdk

import android.app.Application
import org.json.JSONObject
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File
import java.util.UUID
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class StateStoreTest {
    private lateinit var application: Application
    private lateinit var queue: EventQueue
    private lateinit var file: File
    private val reported = mutableListOf<PlingBuddyError>()
    private var anchor: String? = "device-a"

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        queue = EventQueue(application)
        file = stateFile(application)
    }

    private fun store() = StateStore(file, queue, { anchor }, ErrorReporter { it.run() }.apply { listener = { reported.add(it) } })

    /** A store with an accepted installation of user-1, a dirty email and one queued event of each kind. */
    private fun storedUserWithQueuedEvents(): State {
        val store = store()
        assertEquals(StateStore.LoadResult.MISSING, store.load())
        val state = store.updateInScope("application-id", "https://example.com/") { state ->
            state.logIn("user-1")
            state.setRecipientData(ValidRecipientData(mapOf("email" to "a@example.com"), null), onlyChanged = false)
            state.accepted = AcceptedValues("user-1", null, "1.0", "14", null, "{}", emptyMap())
            state
        }!!
        queue.add(EventEndpoint.DEVICES, state.installationId, JSONObject().put("event_type", "app_opened"))
        queue.add(EventEndpoint.DEVICES, null, JSONObject().put("event_type", "permission_granted"))
        return state
    }

    @Test
    fun aRelaunchReadsBackEverythingThatWasStored() {
        val stored = storedUserWithQueuedEvents()

        val reloaded = store()
        assertEquals(StateStore.LoadResult.LOADED, reloaded.load())

        reloaded.read { state ->
            assertEquals(stored.installationId, state.installationId)
            assertEquals(stored.installationSecret, state.installationSecret)
            assertEquals("user-1", state.externalId)
            assertEquals("a@example.com", state.record.fields.getValue("email").value)
            assertTrue(state.record.isDirty)
            assertEquals(stored.accepted, state.accepted)
        }
    }

    @Test
    fun aFileThatCantBeReadYetIsLeftAlone() {
        storedUserWithQueuedEvents()
        val contents = file.readText()
        // A directory in its place can't be read as a file by anyone; read permissions don't stop root.
        val setAside = File(file.path + ".aside")
        file.renameTo(setAside)
        file.mkdir()

        assertEquals(StateStore.LoadResult.UNAVAILABLE, store().load())

        assertTrue(file.isDirectory, "nothing was written in its place")
        file.delete()
        setAside.renameTo(file)
        assertEquals(contents, file.readText())
        assertEquals(2, queue.pending().size)
    }

    @Test
    fun anAnchorThatCantBeReadYetWaits() {
        storedUserWithQueuedEvents()
        anchor = null

        assertEquals(StateStore.LoadResult.UNAVAILABLE, store().load())
        assertEquals(2, queue.pending().size)
    }

    @Test
    fun aCorruptFileIsSetAsideAndTheQueueEmptied() {
        for (contents in listOf("not json", """{"version": 99}""")) {
            storedUserWithQueuedEvents()
            file.writeText(contents)
            reported.clear()

            assertEquals(StateStore.LoadResult.MISSING, store().load())

            assertEquals(contents, File(file.path + ".corrupt").readText())
            assertTrue(!file.exists())
            assertTrue(queue.pending().isEmpty(), "both the stamped and the unstamped event are removed")
            assertEquals(listOf("storage_error"), reported.map { it.code })
        }
    }

    @Test
    fun anotherDevicesFileStartsANewInstallationThatKeepsTheUser() {
        val stored = storedUserWithQueuedEvents()
        anchor = "device-b"

        val store = store()
        assertEquals(StateStore.LoadResult.LOADED, store.load())

        store.read { state ->
            assertNotEquals(stored.installationId, state.installationId)
            assertNotEquals(stored.installationSecret, state.installationSecret)
            assertNull(state.accepted, "the new installation was never accepted")
            assertEquals(0, state.revision)
            assertEquals("user-1", state.externalId)
            assertEquals("a@example.com", state.record.fields.getValue("email").value)
            assertTrue(state.record.isDirty)
            assertEquals("device-b", state.anchor)
        }
        assertTrue(queue.pending().isEmpty(), "both the stamped and the unstamped event are removed")
    }

    @Test
    fun anotherScopeStartsOverAndEmptiesTheQueue() {
        val stored = storedUserWithQueuedEvents()
        val store = store()
        store.load()

        store.updateInScope("other-application", "https://example.com/") { }

        store.read { state ->
            assertNotEquals(stored.installationId, state.installationId)
            assertNull(state.externalId)
            assertTrue(state.record.entries().none())
            assertNull(state.accepted)
        }
        assertTrue(queue.pending().isEmpty())
    }

    @Test
    fun reportersGetCredentialsOnlyForAnAcceptedInstallationWhoseRecipientIsntBeingDeleted() {
        val store = store()
        store.load()
        store.updateInScope("application-id", "https://example.com/") { }
        assertNull(EventCredentials.from(StateStore.peek(file)))

        store.update { it.accepted = AcceptedValues(null, null, "1.0", "14", null, "{}", emptyMap()) }

        val credentials = assertNotNull(EventCredentials.from(StateStore.peek(file)))
        assertEquals("application-id", credentials.applicationId)

        store.update { it.deletion = PendingDeletion(null) }

        assertNull(EventCredentials.from(StateStore.peek(file)), "nothing may reach the backend under it after the delete")
    }

    @Test
    fun credentialsComeFromTheCryptographicRandomSourceInTheBackendsFormat() {
        val secrets = (1..500).map { Credentials.newInstallationSecret() }
        val ids = (1..500).map { Credentials.newInstallationId() }

        assertTrue(secrets.all { Regex("[A-Za-z0-9_-]{43}").matches(it) })
        assertEquals(500, secrets.toSet().size)
        assertTrue(ids.all { UUID.fromString(it).version() == 4 })
    }
}
