package dk.zaur.plingbuddy.sdk

import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Queues the device events: `app_launched`, `app_resumed`, permission changes and
 * `token_refreshed`. They go into the same queue as the native notification
 * events, stamped with the installation if the backend accepted it.
 */
internal class DeviceEvents(
    private val store: StateStore,
    private val queue: EventQueue,
    private val clock: () -> Long,
) {
    private val launched = AtomicBoolean(false)

    /**
     * The app came to the foreground: `app_launched` the first time in this
     * process, `app_resumed` after that.
     */
    fun appForeground() {
        queueEvent(if (launched.getAndSet(true)) "app_resumed" else "app_launched")
    }

    fun tokenRefreshed() = queueEvent("token_refreshed")

    /**
     * Compares [status] with the last one stored. A difference is queued and
     * then stored, so a change that couldn't be queued is tried again;
     * `notDetermined` is stored but never reported. The first reading counts
     * as a change.
     */
    fun recordPermission(status: PermissionStatus) {
        val (last) = store.read { Pair(it.lastPermission, true) } ?: return
        if (last == status.wireName) return
        if (status != PermissionStatus.NOT_DETERMINED) {
            val type = when (status) {
                PermissionStatus.GRANTED -> "permission_granted"
                PermissionStatus.PROVISIONAL -> "permission_provisional"
                else -> "permission_denied"
            }
            if (!queueEvent(type)) return
        }
        store.update { it.lastPermission = status.wireName }
    }

    private fun queueEvent(type: String): Boolean {
        val stamp = store.read { if (it.isAccepted) it.installationId else null }
        val event = JSONObject().put("event_type", type).put("occurred_at", occurredAt(clock()))
        return queue.add(EventEndpoint.DEVICES, stamp, event) != null
    }
}
