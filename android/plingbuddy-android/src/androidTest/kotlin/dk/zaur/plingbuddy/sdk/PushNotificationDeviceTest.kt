package dk.zaur.plingbuddy.sdk

import android.Manifest
import android.app.NotificationManager
import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import com.google.firebase.messaging.RemoteMessage
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * A push from the service, handled by the real system's notification manager
 * and channels, which Robolectric only imitates.
 */
@RunWith(AndroidJUnit4::class)
internal class PushNotificationDeviceTest {
    @get:Rule
    val notificationPermission: GrantPermissionRule =
        if (Build.VERSION.SDK_INT >= 33) GrantPermissionRule.grant(Manifest.permission.POST_NOTIFICATIONS) else GrantPermissionRule.grant()

    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val notificationManager = context.getSystemService(NotificationManager::class.java)

    @After
    fun removeNotifications() = notificationManager.cancelAll()

    @Test
    fun aPushFromTheServiceIsShownOnceAsANotification() {
        val notificationId = UUID.randomUUID().toString()
        val message = RemoteMessage.Builder("plingbuddy@fcm.googleapis.com")
            .setData(mapOf("notification_id" to notificationId, "title" to "Sale", "body" to "Everything is half price"))
            .build()

        assertTrue(PlingBuddyMessaging.handleMessage(context, message), "the service's push is handled by the SDK")
        // FCM delivers at least once: the same notification arriving again is shown only once.
        PlingBuddyMessaging.handleMessage(context, message)

        val shown = notificationManager.activeNotifications.filter { it.tag == notificationId }
        assertEquals(1, shown.size)
        assertEquals("Sale", shown.single().notification.extras.getString("android.title"))
    }

    @Test
    fun aPushFromAnotherSenderIsLeftToTheApp() {
        val message = RemoteMessage.Builder("other@fcm.googleapis.com")
            .setData(mapOf("title" to "Not ours", "body" to "No notification id"))
            .build()

        assertEquals(false, PlingBuddyMessaging.handleMessage(context, message))
        assertTrue(notificationManager.activeNotifications.none { it.notification.extras.getString("android.title") == "Not ours" })
    }
}
