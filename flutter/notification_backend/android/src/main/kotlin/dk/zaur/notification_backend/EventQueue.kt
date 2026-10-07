package dk.zaur.notification_backend

import android.content.Context
import android.util.Log
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.Locale
import java.util.UUID
import java.util.concurrent.TimeUnit

/** The backend endpoint an event is sent to: `events/<wireName>/`. */
internal enum class EventEndpoint(val wireName: String) {
    NOTIFICATIONS("notifications"),
    DEVICES("devices");

    companion object {
        /** Returns the endpoint called [wireName], or null if there's none. */
        fun fromWireName(wireName: String?): EventEndpoint? = entries.firstOrNull { it.wireName == wireName }
    }
}

/**
 * An event waiting in the [EventQueue].
 *
 * @property name The event's file name, which [EventQueue.remove] takes.
 * @property subscriptionId The subscription the event happened on, or null if
 *   the device had none yet.
 * @property event The event as the backend takes it, e.g. `event_type` and
 *   `occurred_at`.
 */
internal data class QueuedEvent(
    val name: String,
    val endpoint: EventEndpoint,
    val subscriptionId: String?,
    val event: JSONObject,
)

/**
 * Keeps events on disk until they're sent, one JSON file per event, in
 * `noBackupFilesDir`, so Auto Backup never restores another device's events.
 *
 * A file is written under a temporary name and then renamed, which is atomic,
 * so readers see a whole event or none. Adding never rewrites a shared file,
 * so threads (Dart's send and the messaging service) can add and remove at
 * the same time without a lock and without losing each other's events. Two
 * senders may then send the same event, which the backend allows.
 *
 * File names start with the creation time, so sorting them sorts the events
 * oldest first.
 *
 * @param context Any context; only its application's files are used.
 * @param capacity How many events to keep. Adding past it drops the oldest.
 * @param maxAgeMillis How old an event may get before [pending] drops it.
 * @param clock The current time in milliseconds; tests pass their own.
 */
internal class EventQueue(
    context: Context,
    private val capacity: Int = DEFAULT_CAPACITY,
    private val maxAgeMillis: Long = DEFAULT_MAX_AGE_MILLIS,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val directory = File(context.noBackupFilesDir, DIRECTORY_NAME)

    /**
     * Stores [event] for [endpoint], stamped with [subscriptionId], and drops
     * the oldest events past the capacity. Returns the event's name, or null
     * if it couldn't be stored.
     */
    fun add(endpoint: EventEndpoint, subscriptionId: String?, event: JSONObject): String? {
        val body = JSONObject()
            .put(ENDPOINT_KEY, endpoint.wireName)
            .put(SUBSCRIPTION_ID_KEY, subscriptionId ?: JSONObject.NULL)
            .put(EVENT_KEY, event)
        val name = String.format(Locale.ROOT, "%013d-%s%s", clock(), UUID.randomUUID(), EVENT_SUFFIX)
        val temporaryFile = File(directory, name + TEMPORARY_SUFFIX)
        try {
            directory.mkdirs()
            // Android's JSONObject answers null instead of throwing for a value
            // JSON can't hold, such as NaN.
            val text: String = body.toString() ?: throw IOException("The event isn't valid JSON")
            FileOutputStream(temporaryFile).use { output ->
                output.write(text.toByteArray(Charsets.UTF_8))
                // On disk before the rename, so a power loss can't leave an
                // event file with nothing in it.
                output.fd.sync()
            }
            if (!temporaryFile.renameTo(File(directory, name))) throw IOException("Could not rename $temporaryFile")
        } catch (error: IOException) {
            Log.w(TAG, "Could not queue an event", error)
            temporaryFile.delete()
            return null
        }
        dropOldestPastCapacity()
        return name
    }

    /**
     * Returns the queued events, oldest first. Events older than the maximum
     * age, unreadable files and temporary files left by a crash are deleted.
     */
    fun pending(): List<QueuedEvent> {
        val now = clock()
        val events = mutableListOf<QueuedEvent>()
        for (file in listFiles().sortedBy { it.name }) {
            if (file.name.endsWith(TEMPORARY_SUFFIX)) {
                // Aged by the time in its name, like events, rather than by the
                // file's date. A fresh one may still be being written by
                // another thread.
                val createdAt = createdAt(file.name.removeSuffix(TEMPORARY_SUFFIX))
                if (createdAt == null || now - createdAt > STALE_TEMPORARY_FILE_MILLIS) file.delete()
                continue
            }
            val createdAt = createdAt(file.name)
            if (createdAt == null || now - createdAt > maxAgeMillis) {
                file.delete()
                continue
            }
            read(file)?.let { events.add(it) }
        }
        return events
    }

    /**
     * Deletes the events called [names], for example once they're sent. A
     * name that isn't an event's, or whose event is already gone, is ignored.
     */
    fun remove(names: Collection<String>) {
        // The names come from Dart, so only plain event names may reach the
        // file system, never a path such as `../shared_prefs/...`.
        names.filter { EVENT_NAME.matches(it) }.forEach { File(directory, it).delete() }
    }

    private fun dropOldestPastCapacity() {
        val eventFiles = listFiles().filter { EVENT_NAME.matches(it.name) }.sortedBy { it.name }
        eventFiles.take((eventFiles.size - capacity).coerceAtLeast(0)).forEach { it.delete() }
    }

    private fun listFiles(): List<File> = directory.listFiles()?.toList() ?: emptyList()

    private fun createdAt(name: String): Long? =
        if (EVENT_NAME.matches(name)) name.substring(0, TIMESTAMP_LENGTH).toLongOrNull() else null

    /** Reads [file], deleting it if it's unreadable; null if it's gone or unreadable. */
    private fun read(file: File): QueuedEvent? {
        val text = try {
            file.readText(Charsets.UTF_8)
        } catch (error: IOException) {
            // Most likely removed by another thread after it was listed.
            return null
        }
        return try {
            val body = JSONObject(text)
            val endpoint = EventEndpoint.fromWireName(body.getString(ENDPOINT_KEY))
                ?: throw JSONException("Unknown endpoint")
            val subscriptionId = if (body.isNull(SUBSCRIPTION_ID_KEY)) null else body.getString(SUBSCRIPTION_ID_KEY)
            QueuedEvent(file.name, endpoint, subscriptionId, body.getJSONObject(EVENT_KEY))
        } catch (error: JSONException) {
            Log.w(TAG, "Discarding an unreadable queued event", error)
            file.delete()
            null
        }
    }

    private companion object {
        const val TAG = "notification_backend"
        const val DIRECTORY_NAME = "notification_backend_events"
        const val DEFAULT_CAPACITY = 1000
        val DEFAULT_MAX_AGE_MILLIS = TimeUnit.DAYS.toMillis(30)
        val STALE_TEMPORARY_FILE_MILLIS = TimeUnit.MINUTES.toMillis(1)

        const val EVENT_SUFFIX = ".json"
        const val TEMPORARY_SUFFIX = ".tmp"
        const val TIMESTAMP_LENGTH = 13
        val EVENT_NAME = Regex("""\d{13}-[0-9a-f-]{36}\.json""")

        const val ENDPOINT_KEY = "endpoint"
        const val SUBSCRIPTION_ID_KEY = "subscription_id"
        const val EVENT_KEY = "event"
    }
}
