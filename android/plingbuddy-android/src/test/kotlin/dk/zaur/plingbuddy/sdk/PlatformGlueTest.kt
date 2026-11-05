package dk.zaur.plingbuddy.sdk

import android.app.Application
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.BadParcelableException
import android.os.Build
import android.os.Looper
import android.provider.Settings
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class PlatformGlueTest {
    private lateinit var application: Application
    private lateinit var notificationManager: NotificationManager

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        // The test manifest declares no target SDK, and without 33 no permission is ever requested.
        application.applicationInfo.targetSdkVersion = Build.VERSION_CODES.TIRAMISU
        notificationManager = application.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    }

    @After
    fun tearDown() = PlingBuddy.reset()

    private fun idleMainLooper() = shadowOf(Looper.getMainLooper()).idle()

    @Test
    fun thePermissionActivityIsNotExported() {
        val info = application.packageManager.getActivityInfo(ComponentName(application, PlingBuddyPermissionActivity::class.java), 0)

        assertFalse(info.exported)
    }

    @Test
    fun thePermissionReadsAsNotDeterminedOnlyUntilItWasAnsweredOrEnabled() {
        shadowOf(notificationManager).setNotificationsEnabled(false)
        assertEquals(PermissionStatus.NOT_DETERMINED, NotificationPermission.status(application))

        shadowOf(notificationManager).setNotificationsEnabled(true)
        assertEquals(PermissionStatus.GRANTED, NotificationPermission.status(application))

        shadowOf(notificationManager).setNotificationsEnabled(false)
        assertEquals(PermissionStatus.DENIED, NotificationPermission.status(application), "turned off after being enabled")
    }

    @Test
    fun askingWhenNotificationsAreEnabledAnswersGrantedAndCreatesTheChannel() {
        shadowOf(notificationManager).setNotificationsEnabled(true)

        val answer = CoroutineScope(Dispatchers.Unconfined).async { PermissionPrompter.ask(application, null) }
        idleMainLooper()

        assertEquals(PermissionStatus.GRANTED, answer.getCompleted())
        assertNotNull(notificationManager.getNotificationChannel("plingbuddy_default"))
        assertNull(shadowOf(application).nextStartedActivity, "no prompt is shown")
    }

    @Test
    fun theSdksActivityPromptsAndAnswersTheCaller() {
        shadowOf(notificationManager).setNotificationsEnabled(false)
        val answer = CoroutineScope(Dispatchers.Unconfined).async { PermissionPrompter.ask(application, null) }
        val second = CoroutineScope(Dispatchers.Unconfined).async { PermissionPrompter.ask(application, null) }
        idleMainLooper()

        val started = shadowOf(application).nextStartedActivity
        assertEquals(PlingBuddyPermissionActivity::class.java.name, started.component?.className)
        assertNull(shadowOf(application).nextStartedActivity, "two callers share one prompt")
        val controller = Robolectric.buildActivity(PlingBuddyPermissionActivity::class.java, started).setup()
        assertEquals(android.Manifest.permission.POST_NOTIFICATIONS, shadowOf(controller.get()).lastRequestedPermission.requestedPermissions.single())

        shadowOf(notificationManager).setNotificationsEnabled(true)
        controller.get().onRequestPermissionsResult(0x4E42, arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), intArrayOf(PackageManager.PERMISSION_GRANTED))
        controller.destroy()
        idleMainLooper()

        assertEquals(PermissionStatus.GRANTED, answer.getCompleted())
        assertEquals(PermissionStatus.GRANTED, second.getCompleted())
        assertTrue(NotificationPermission.wasRequested(application))
    }

    @Test
    fun anEarlierPromptsStartTimeoutDoesntAnswerALaterPrompt() {
        shadowOf(notificationManager).setNotificationsEnabled(false)
        val first = CoroutineScope(Dispatchers.Unconfined).async { PermissionPrompter.ask(application, null) }
        idleMainLooper()
        PermissionPrompter.activityStarted()
        PermissionPrompter.finished()
        assertEquals(PermissionStatus.NOT_DETERMINED, first.getCompleted())
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(2_900))

        val second = CoroutineScope(Dispatchers.Unconfined).async { PermissionPrompter.ask(application, null) }
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(200))

        assertFalse(second.isCompleted, "the first prompt's timeout fired while the second activity was starting")
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(3_000))
        assertTrue(second.isCompleted, "the second prompt's own timeout answers it")
    }

    @Test
    fun concurrentTokenRequestsShareOneFetch() {
        val callbacks = mutableListOf<(String?) -> Unit>()
        val platform = AndroidPlatform(application) { callback -> callbacks.add(callback) }

        val first = CoroutineScope(Dispatchers.Unconfined).async { platform.pushToken() }
        val second = CoroutineScope(Dispatchers.Unconfined).async { platform.pushToken() }
        callbacks.single()("push-token")

        assertEquals("push-token", first.getCompleted())
        assertEquals("push-token", second.getCompleted())
    }

    @Test
    fun aTokenSourceThatFailsAnswersNoToken() {
        // Firebase isn't set up in the tests, as in an app without google-services.json.
        val platform = AndroidPlatform(application)

        val token = CoroutineScope(Dispatchers.Unconfined).async { platform.pushToken() }

        assertNull(token.getCompleted())
    }

    @Test
    fun aTapIsReportedOnceOnlyWhenTheSdkMadeItAndNotWhenReplayedFromRecents() {
        val queue = EventQueue(application)
        val notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"
        // What the SDK's tap intents carry; see NotificationDisplayerTest.
        val tapKey = TapKey.get(application)
        val tap = Intent().putExtra(EXTRA_NOTIFICATION_ID, notificationId).putExtra(EXTRA_TAP_KEY, tapKey)
        val replay = Intent().putExtra(EXTRA_NOTIFICATION_ID, notificationId).putExtra(EXTRA_TAP_KEY, tapKey)
            .addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)
        // Another app can start the exported launch activity with any id, but can't know the key.
        val forged = Intent().putExtra(EXTRA_NOTIFICATION_ID, "0b1e6f4a-7c2d-4e8b-a3f9-5d6c7e8f9a01")

        PlingBuddy.handleIntent(application, tap)
        PlingBuddy.handleIntent(application, tap)
        PlingBuddy.handleIntent(application, replay)
        PlingBuddy.handleIntent(application, forged)
        waitForReports()

        val queued = queue.pending()
        assertEquals(listOf("opened"), queued.map { it.event.getString("event_type") })
        assertEquals(notificationId, queued.single().event.getString("notification_id"))
    }

    @Test
    fun anIntentWhoseExtrasCantBeReadIsIgnoredWithoutCrashing() {
        // What Android does with extras another app built from a class this app doesn't have.
        val unreadable = object : Intent() {
            override fun getStringExtra(name: String?): String? = throw BadParcelableException("ClassNotFoundException when unmarshalling")
        }

        PlingBuddy.handleIntent(application, unreadable)
        waitForReports()

        assertTrue(EventQueue(application).pending().isEmpty())
    }

    @Test
    fun initializeOutsideTheMainProcessDoesNothing() {
        val errors = mutableListOf<String>()
        PlingBuddy.setErrorListener { errors.add(it.code) }
        PlingBuddy.isMainProcess = { false }

        PlingBuddy.initialize(application, Configuration("app-1"))
        PlingBuddy.logout()
        idleMainLooper()

        assertEquals(listOf("not_initialized"), errors)
        assertFalse(stateFile(application).exists())
    }

    @Test
    fun aDeletionAskedForWithACallbackIsSavedBeforeTheNextCall() {
        PlingBuddy.isMainProcess = { true }
        Settings.Secure.putString(application.contentResolver, Settings.Secure.ANDROID_ID, "device-a")
        PlingBuddy.initialize(application, Configuration("app-1"), externalId = "user-x")

        PlingBuddy.deleteRecipient { }
        PlingBuddy.logout()

        val state = assertNotNull(StateStore.peek(stateFile(application)))
        assertEquals(PendingDeletion("user-x"), state.deletion, "the signed-in user is the one deleted")
        assertEquals("user-x", state.externalId, "the logout waits for the deletion")
    }

    /** Waits for the report thread, by queueing a task behind the reports. */
    private fun waitForReports() {
        val done = java.util.concurrent.FutureTask { }
        nativeReportExecutor.execute(done)
        done.get()
    }
}
