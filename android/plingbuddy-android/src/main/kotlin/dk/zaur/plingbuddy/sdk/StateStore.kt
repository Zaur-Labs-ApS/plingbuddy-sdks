package dk.zaur.plingbuddy.sdk

import android.content.Context
import android.util.Log
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** The state file, in `noBackupFilesDir`, which cloud backup and device transfer leave out. */
internal fun stateFile(context: Context): File = File(context.noBackupFilesDir, StateStore.FILE_NAME)

/**
 * Keeps the brain's [State] in one JSON file, written atomically: to
 * `<name>.tmp`, synced to disk, then renamed. One file means everything is
 * restored together or not at all, and readers in other components (the
 * messaging service, the dismiss receiver) see the old file or the new one,
 * never a mix.
 *
 * Every read and change runs under one short lock that never waits on the
 * network, and the file is written while it's held, so two writes can't land
 * out of order and lose a dirty mark or roll the revision back.
 *
 * @param readAnchor The device anchor (`ANDROID_ID`), or null if it can't be
 *   read yet. It stays on the device.
 * @param isStorageUnlocked Whether the file's credential-encrypted storage can
 *   be read: false in direct boot, before the user's first unlock, when the
 *   file looks missing although it isn't.
 */
internal class StateStore(
    private val file: File,
    private val queue: EventQueue,
    private val readAnchor: () -> String?,
    private val reporter: ErrorReporter,
    private val isStorageUnlocked: () -> Boolean = { true },
) {
    /** What [load] found. */
    enum class LoadResult {
        /** A state was read, or made again after a corrupt file or another device's anchor. */
        LOADED,

        /** There's no state yet; `initialize` makes one. */
        MISSING,

        /** The file or the anchor can't be read yet; nothing may be sent or written. */
        UNAVAILABLE,
    }

    private val lock = ReentrantLock()
    private var state: State? = null

    /**
     * Reads the file, unless a state is loaded already.
     *
     * A file that can't be decoded, or has an unknown version, is renamed
     * `<name>.corrupt`, reported, and the event queue is emptied: without a
     * readable anchor the device can't tell whether its unstamped events are
     * its own. A file made on another device, which a device-to-device
     * transfer can copy, becomes a new installation that keeps the desired
     * state, so the user's recipient gets two devices instead of two phones
     * sharing one; the queue is emptied for the same reason.
     */
    fun load(): LoadResult = lock.withLock {
        if (state != null) return LoadResult.LOADED
        if (!isStorageUnlocked()) return LoadResult.UNAVAILABLE
        val anchor = readAnchor() ?: return LoadResult.UNAVAILABLE
        if (!file.exists()) return LoadResult.MISSING
        val text = try {
            file.readText(Charsets.UTF_8)
        } catch (error: IOException) {
            Log.w(TAG, "The state file can't be read yet: ${error.javaClass.simpleName}")
            return LoadResult.UNAVAILABLE
        }
        val loaded = try {
            StateCodec.decode(JSONObject(text))
        } catch (error: JSONException) {
            setAsideCorruptFile()
            return LoadResult.MISSING
        }
        if (loaded.anchor != anchor) {
            queue.clear()
            loaded.anchor = anchor
            loaded.startNewInstallation()
            loaded.lastAcceptedToken = null
            loaded.lastPermission = null
            state = loaded
            save(loaded)
            return LoadResult.LOADED
        }
        state = loaded
        LoadResult.LOADED
    }

    /** Runs [block] on the loaded state under the lock, or answers null when none is loaded. */
    fun <T> read(block: (State) -> T): T? = lock.withLock { state?.let(block) }

    /**
     * Changes the loaded state under the lock and writes it. Answers null when
     * none is loaded. A failed write is reported, and the change stays in
     * memory.
     */
    fun <T> update(block: (State) -> T): T? = lock.withLock {
        val current = state ?: return null
        val result = block(current)
        save(current)
        result
    }

    /** Like [update], but answers null also when the change couldn't be written, for a snapshot that must never be sent unsaved. */
    fun <T> updateSaved(block: (State) -> T): T? = lock.withLock {
        val current = state ?: return null
        val result = block(current)
        if (save(current)) result else null
    }

    /**
     * Makes sure a state exists for the scope ([applicationId], [baseUrl])
     * and changes it with [block]. Another scope than the stored one starts
     * over: a new installation, a reset desired state and an emptied event
     * queue, since those belong to the other application or backend. Answers
     * null when the anchor can't be read yet.
     */
    fun <T> updateInScope(applicationId: String, baseUrl: String, block: (State) -> T): T? = lock.withLock {
        val current = state
        if (current == null || current.applicationId != applicationId || current.baseUrl != baseUrl) {
            val anchor = readAnchor() ?: return null
            if (current != null) queue.clear()
            state = State(applicationId, baseUrl, Credentials.newInstallationId(), Credentials.newInstallationSecret(), anchor)
        }
        update(block)
    }

    /** Puts [newState] in place of the stored one; for tests and the conformance runner. */
    fun replace(newState: State?) = lock.withLock {
        state = newState
        if (newState != null) save(newState) else file.delete()
    }

    private fun save(current: State): Boolean {
        val temporaryFile = File(file.path + TEMPORARY_SUFFIX)
        return try {
            file.parentFile?.mkdirs()
            FileOutputStream(temporaryFile).use { output ->
                output.write(StateCodec.encode(current).toString().toByteArray(Charsets.UTF_8))
                // On disk before the rename, so a power loss can't leave an empty state.
                output.fd.sync()
            }
            if (!temporaryFile.renameTo(file)) throw IOException("rename failed")
            true
        } catch (error: IOException) {
            temporaryFile.delete()
            reporter.report(ErrorCode.STORAGE_ERROR, "The SDK's state couldn't be saved: ${error.javaClass.simpleName}")
            false
        }
    }

    private fun setAsideCorruptFile() {
        queue.clear()
        val corrupt = File(file.path + CORRUPT_SUFFIX)
        corrupt.delete()
        if (!file.renameTo(corrupt)) file.delete()
        reporter.report(ErrorCode.STORAGE_ERROR, "The SDK's state file was unreadable and was set aside; the device starts a new installation")
    }

    companion object {
        const val FILE_NAME = "plingbuddy_state.json"
        private const val TAG = "plingbuddy"
        private const val TEMPORARY_SUFFIX = ".tmp"
        private const val CORRUPT_SUFFIX = ".corrupt"

        /**
         * Reads the state file without loading it, for components that run
         * without the brain, such as the messaging service in a fresh
         * process. Answers null when there's none or it can't be read.
         */
        fun peek(file: File): State? = try {
            StateCodec.decode(JSONObject(file.readText(Charsets.UTF_8)))
        } catch (error: IOException) {
            null
        } catch (error: JSONException) {
            null
        }
    }
}

/**
 * What the one-shot event reporters need to send events: an installation the
 * backend accepted, with its credentials and scope.
 *
 * @property baseUrl The service's root URL, with a trailing slash.
 * @property deletionPending Whether a deletion of the installation's recipient
 *   is pending. Events are then stamped with the installation but not sent:
 *   nothing may reach the backend under it after the delete, and once it's
 *   deleted, the stamp marks them as another installation's, to remove.
 */
internal data class EventCredentials(
    val applicationId: String,
    val baseUrl: String,
    val installationId: String,
    val installationSecret: String,
    val deletionPending: Boolean = false,
) {
    companion object {
        /** The credentials in [state], or null while its installation was never accepted. */
        fun from(state: State?): EventCredentials? =
            if (state == null || !state.isAccepted) null
            else EventCredentials(state.applicationId, state.baseUrl, state.installationId, state.installationSecret, state.deletion != null)
    }
}
