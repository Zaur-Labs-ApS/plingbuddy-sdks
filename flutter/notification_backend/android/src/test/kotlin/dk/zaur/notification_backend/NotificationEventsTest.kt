package dk.zaur.notification_backend

import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class NotificationEventsTest {
    private val notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"
    private val millis = 1_791_365_400_123L // 2026-10-07T09:30:00.123Z

    // MARK: - isNotificationUuid

    @Test
    fun isNotificationUuid_acceptsTheCanonicalFormInEitherCase() {
        assertTrue(isNotificationUuid(notificationId))
        assertTrue(isNotificationUuid(notificationId.uppercase()))
    }

    @Test
    fun isNotificationUuid_refusesWhatTheBackendRefuses() {
        for (id in listOf("", "id-1", "1-1-1-1-1", "{$notificationId}", "$notificationId ", notificationId.drop(1))) {
            assertFalse(isNotificationUuid(id), id)
        }
    }

    // MARK: - notificationEvent

    @Test
    fun notificationEvent_hasTheIdTypeAndTime() {
        val event = notificationEvent(notificationId, NotificationEventType.RECEIVED, millis)!!

        assertEquals(notificationId, event.getString("notification_id"))
        assertEquals("received", event.getString("event_type"))
        assertEquals(occurredAt(millis), event.getString("occurred_at"))
        assertFalse(event.has("reason"))
    }

    @Test
    fun notificationEvent_sendsTheReasonsWireName() {
        val permission = notificationEvent(notificationId, NotificationEventType.SUPPRESSED, millis, SuppressionReason.PERMISSION_DENIED)!!
        val channel = notificationEvent(notificationId, NotificationEventType.SUPPRESSED, millis, SuppressionReason.CHANNEL_DISABLED)!!

        assertEquals("permission_denied", permission.getString("reason"))
        assertEquals("channel_disabled", channel.getString("reason"))
    }

    @Test
    fun notificationEvent_isNullForAnIdThatIsntAUuid() {
        assertNull(notificationEvent("id-1", NotificationEventType.RECEIVED, millis))
    }

    @Test
    fun notificationEventTypes_haveTheBackendsNames() {
        assertEquals(
            listOf("received", "displayed", "suppressed", "opened", "dismissed"),
            NotificationEventType.entries.map { it.wireName },
        )
    }
}
