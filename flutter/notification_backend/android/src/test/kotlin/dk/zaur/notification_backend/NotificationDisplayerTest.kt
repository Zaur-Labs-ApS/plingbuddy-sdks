package dk.zaur.notification_backend

import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/*
 * Builds and posts notifications against Robolectric's NotificationManager, the way the messaging
 * service does when a push arrives.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class NotificationDisplayerTest {
    private lateinit var application: Application
    private lateinit var notificationManager: NotificationManager
    private lateinit var imageLoader: FakeImageLoader
    private lateinit var displayer: NotificationDisplayer

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        notificationManager = application.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        shadowOf(notificationManager).setNotificationsEnabled(true)
        registerLaunchActivity()
        imageLoader = FakeImageLoader()
        displayer = NotificationDisplayer(application, SeenNotificationIds(application), imageLoader)
    }

    @Test
    fun show_postsTheTitleAndBodyTaggedWithTheNotificationId() {
        val outcome = displayer.show(message(notificationId = "id-1", title = "Hello", body = "World"))

        assertEquals(DisplayOutcome.Displayed, outcome)
        val posted = notificationManager.activeNotifications.single()
        assertEquals("id-1", posted.tag)
        assertEquals("Hello", posted.notification.extras.getCharSequence(Notification.EXTRA_TITLE).toString())
        assertEquals("World", posted.notification.extras.getCharSequence(Notification.EXTRA_TEXT).toString())
        assertEquals(NOTIFICATION_CHANNEL_ID, posted.notification.channelId)
        assertEquals(R.drawable.notification_backend_ic_notification, posted.notification.smallIcon.resId)
        assertTrue(posted.notification.flags and Notification.FLAG_AUTO_CANCEL != 0)
    }

    @Test
    fun show_postsABodyWithoutATitle() {
        displayer.show(message(notificationId = "id-1", title = null, body = "World"))

        val posted = notificationManager.activeNotifications.single()
        assertNull(posted.notification.extras.getCharSequence(Notification.EXTRA_TITLE))
        assertEquals("World", posted.notification.extras.getCharSequence(Notification.EXTRA_TEXT).toString())
    }

    @Test
    fun show_ignoresAMessageWithoutTitleOrBody() {
        val outcome = displayer.show(message(notificationId = "id-1", title = null, body = null))

        assertEquals(DisplayOutcome.Ignored, outcome)
        assertTrue(notificationManager.activeNotifications.isEmpty())
    }

    @Test
    fun show_givesMessagesWithoutAnIdTheirOwnTag() {
        displayer.show(message(notificationId = null, title = "First"))
        displayer.show(message(notificationId = null, title = "First"))

        val tags = notificationManager.activeNotifications.map { it.tag }
        assertEquals(2, tags.size)
        assertNotEquals(tags[0], tags[1])
    }

    @Test
    fun show_skipsAnIdItAlreadyShowed() {
        displayer.show(message(notificationId = "id-1", title = "First"))

        val outcome = displayer.show(message(notificationId = "id-1", title = "Second"))

        assertEquals(DisplayOutcome.Duplicate, outcome)
        val posted = notificationManager.activeNotifications.single()
        assertEquals("First", posted.notification.extras.getCharSequence(Notification.EXTRA_TITLE).toString())
    }

    @Test
    fun show_skipsAnIdItAlreadyShowedAfterTheUserDismissedIt() {
        displayer.show(message(notificationId = "id-1"))
        notificationManager.cancelAll()

        val outcome = displayer.show(message(notificationId = "id-1"))

        assertEquals(DisplayOutcome.Duplicate, outcome)
        assertTrue(notificationManager.activeNotifications.isEmpty())
    }

    @Test
    fun show_remembersIdsAcrossInstances() {
        displayer.show(message(notificationId = "id-1"))
        notificationManager.cancelAll()

        val outcome = NotificationDisplayer(application, SeenNotificationIds(application), imageLoader)
            .show(message(notificationId = "id-1"))

        assertEquals(DisplayOutcome.Duplicate, outcome)
    }

    @Test
    fun show_suppressesWhenNotificationsAreOff() {
        shadowOf(notificationManager).setNotificationsEnabled(false)

        val outcome = displayer.show(message(notificationId = "id-1"))

        assertEquals(DisplayOutcome.Suppressed(SuppressionReason.PERMISSION_DENIED), outcome)
        assertTrue(notificationManager.activeNotifications.isEmpty())
    }

    @Test
    fun show_countsASuppressedIdAsSeen() {
        shadowOf(notificationManager).setNotificationsEnabled(false)
        displayer.show(message(notificationId = "id-1"))
        shadowOf(notificationManager).setNotificationsEnabled(true)

        val outcome = displayer.show(message(notificationId = "id-1"))

        assertEquals(DisplayOutcome.Duplicate, outcome)
    }

    @Test
    fun show_suppressesWhenTheUserTurnedTheChannelOff() {
        ensureNotificationChannel(application)
        notificationManager.getNotificationChannel(NOTIFICATION_CHANNEL_ID).importance =
            NotificationManager.IMPORTANCE_NONE

        val outcome = displayer.show(message(notificationId = "id-1"))

        assertEquals(DisplayOutcome.Suppressed(SuppressionReason.CHANNEL_DISABLED), outcome)
        assertTrue(notificationManager.activeNotifications.isEmpty())
    }

    @Test
    fun show_createsAHighImportanceChannelWithTheDefaultName() {
        displayer.show(message(notificationId = "id-1"))

        val channel = notificationManager.getNotificationChannel(NOTIFICATION_CHANNEL_ID)
        assertEquals("Notifications", channel.name.toString())
        assertEquals(NotificationManager.IMPORTANCE_HIGH, channel.importance)
    }

    @Test
    fun show_opensTheLaunchActivityWithTheNotificationId() {
        displayer.show(message(notificationId = "id-1"))

        val intent = tapIntent("id-1")
        assertEquals(ComponentName(application, LAUNCH_ACTIVITY), intent.component)
        assertEquals("id-1", intent.getStringExtra(EXTRA_NOTIFICATION_ID))
        assertTrue(intent.flags and Intent.FLAG_ACTIVITY_SINGLE_TOP != 0)
    }

    @Test
    fun show_keepsEachNotificationsOwnIdOnTap() {
        displayer.show(message(notificationId = "id-1"))
        displayer.show(message(notificationId = "id-2"))

        assertEquals("id-1", tapIntent("id-1").getStringExtra(EXTRA_NOTIFICATION_ID))
        assertEquals("id-2", tapIntent("id-2").getStringExtra(EXTRA_NOTIFICATION_ID))
    }

    @Test
    fun show_opensTheAppWithoutAnIdForOtherSenders() {
        displayer.show(message(notificationId = null))

        val posted = notificationManager.activeNotifications.single()
        val intent = shadowOf(posted.notification.contentIntent).savedIntent
        assertFalse(intent.hasExtra(EXTRA_NOTIFICATION_ID))
    }

    @Test
    fun show_showsTheLoadedImageAsABigPicture() {
        imageLoader.image = Bitmap.createBitmap(100, 50, Bitmap.Config.ARGB_8888)

        displayer.show(message(notificationId = "id-1", imageUrl = "https://example.com/picture.png"))

        assertEquals(listOf("https://example.com/picture.png"), imageLoader.requestedUrls)
        val extras = notificationManager.activeNotifications.single().notification.extras
        assertEquals(BIG_PICTURE_TEMPLATE, extras.getString(Notification.EXTRA_TEMPLATE))
        assertEquals("Body", extras.getCharSequence(Notification.EXTRA_SUMMARY_TEXT).toString())
    }

    @Test
    fun show_showsTextOnlyWhenTheImageDoesNotLoad() {
        imageLoader.image = null

        val outcome = displayer.show(message(notificationId = "id-1", imageUrl = "https://example.com/picture.png"))

        assertEquals(DisplayOutcome.Displayed, outcome)
        val extras = notificationManager.activeNotifications.single().notification.extras
        assertEquals(BIG_TEXT_TEMPLATE, extras.getString(Notification.EXTRA_TEMPLATE))
    }

    @Test
    fun show_loadsNoImageForANotificationItDoesNotShow() {
        displayer.show(message(notificationId = "id-1"))
        shadowOf(notificationManager).setNotificationsEnabled(false)

        displayer.show(message(notificationId = "id-1", imageUrl = "https://example.com/duplicate.png"))
        displayer.show(message(notificationId = "id-2", imageUrl = "https://example.com/suppressed.png"))

        assertTrue(imageLoader.requestedUrls.isEmpty())
    }

    @Test
    @Config(sdk = [24])
    fun show_postsWithoutAChannelBeforeAndroid8() {
        val outcome = displayer.show(message(notificationId = "id-1"))

        assertEquals(DisplayOutcome.Displayed, outcome)
        assertEquals(1, shadowOf(notificationManager).allNotifications.size)
    }

    private fun message(
        notificationId: String?,
        title: String? = "Title",
        body: String? = "Body",
        imageUrl: String? = null,
    ) = PushMessage(notificationId = notificationId, title = title, body = body, imageUrl = imageUrl)

    private fun tapIntent(tag: String): Intent {
        val posted = notificationManager.activeNotifications.single { it.tag == tag }
        return shadowOf(posted.notification.contentIntent).savedIntent
    }

    /** The test app has no activities, so give it a launcher one to open. */
    private fun registerLaunchActivity() {
        val component = ComponentName(application, LAUNCH_ACTIVITY)
        val packageManager = shadowOf(application.packageManager)
        packageManager.addActivityIfNotPresent(component)
        packageManager.addIntentFilterForActivity(
            component,
            IntentFilter(Intent.ACTION_MAIN).apply { addCategory(Intent.CATEGORY_LAUNCHER) },
        )
    }

    private companion object {
        const val LAUNCH_ACTIVITY = "dk.zaur.example.MainActivity"
        const val BIG_PICTURE_TEMPLATE = "android.app.Notification\$BigPictureStyle"
        const val BIG_TEXT_TEMPLATE = "android.app.Notification\$BigTextStyle"
    }
}

/** Answers every load with [image] and records the requested URLs. */
private class FakeImageLoader : ImageLoader {
    var image: Bitmap? = null
    val requestedUrls = mutableListOf<String>()

    override fun load(url: String): Bitmap? {
        requestedUrls.add(url)
        return image
    }
}
