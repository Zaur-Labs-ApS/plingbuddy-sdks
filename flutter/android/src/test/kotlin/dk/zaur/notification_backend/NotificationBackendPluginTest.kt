package dk.zaur.notification_backend

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.app.Application
import android.app.NotificationManager
import android.content.Context
import android.content.DialogInterface
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlertDialog
import org.robolectric.shadows.ShadowBuild
import org.robolectric.shadows.ShadowDialog
import java.io.File
import java.time.Duration
import java.util.Locale
import java.util.TimeZone
import org.json.JSONObject
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNotSame
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

/*
 * Runs the Kotlin side of the plugin against Robolectric's Android framework, so permission
 * requests and dialogs behave like on a device. FCM is replaced by a [FakeTokenSource]; Firebase
 * itself is never initialized here.
 *
 * Run from `example/android/` with `./gradlew :notification_backend:testDebugUnitTest`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class NotificationBackendPluginTest {
    private lateinit var application: Application
    private lateinit var activity: Activity
    private lateinit var activityBinding: ActivityPluginBinding
    private lateinit var flutterBinding: FlutterPlugin.FlutterPluginBinding
    private lateinit var tokenSource: FakeTokenSource
    private lateinit var transport: FakeTransport
    private lateinit var plugin: NotificationBackendPlugin

    private val notificationId = "5f0c6f2e-8d0a-4f43-9a51-1c6f0e0a7b2d"

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        // The library's test manifest declares no targetSdk; host apps target 13+.
        application.applicationInfo.targetSdkVersion = Build.VERSION_CODES.TIRAMISU
        activity = Robolectric.buildActivity(Activity::class.java).setup().get()

        flutterBinding = Mockito.mock(FlutterPlugin.FlutterPluginBinding::class.java)
        Mockito.`when`(flutterBinding.applicationContext).thenReturn(application)
        Mockito.`when`(flutterBinding.binaryMessenger).thenReturn(Mockito.mock(BinaryMessenger::class.java))

        activityBinding = bindingFor(activity)
        tokenSource = FakeTokenSource()
        transport = FakeTransport()
        SharedStateStore(application).write(SharedState("application-id", "https://example.com/push/", "subscription-id"))
        plugin = attachedPlugin()

        setNotificationsEnabled(false)
    }

    // MARK: - Method calls

    @Test
    fun unknownMethod_isNotImplemented() {
        val result = call("getPlatformVersion")

        Mockito.verify(result).notImplemented()
    }

    // MARK: - getToken

    @Test
    fun getToken_returnsNullWhenNotificationsAreDisabled() {
        val result = call("getToken")

        Mockito.verify(result).success(null)
        assertNull(shadowOf(activity).lastRequestedPermission)
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun getToken_worksWithoutAnActivity() {
        plugin.onDetachedFromActivity()
        setNotificationsEnabled(true)
        tokenSource.token = "fcm-token"

        val result = call("getToken")

        Mockito.verify(result).success("fcm-token")
    }

    @Test
    fun getToken_returnsNullWhenFirebaseIsNotConfigured() {
        setNotificationsEnabled(true)
        plugin = NotificationBackendPlugin()
        plugin.onAttachedToEngine(flutterBinding)

        val result = call("getToken")

        Mockito.verify(result).success(null)
    }

    @Test
    fun getToken_returnsTheTokenFromTheSource() {
        setNotificationsEnabled(true)
        tokenSource.token = "fcm-token"

        val result = call("getToken")

        Mockito.verify(result).success("fcm-token")
    }

    @Test
    fun getToken_givesUpWhenTheSourceDoesNotAnswer() {
        setNotificationsEnabled(true)
        tokenSource.answersRightAway = false

        val result = call("getToken")
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(14))
        Mockito.verifyNoInteractions(result)

        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(1))
        Mockito.verify(result).success(null)
    }

    @Test
    fun getToken_ignoresATokenArrivingAfterTheTimeout() {
        setNotificationsEnabled(true)
        tokenSource.answersRightAway = false
        val timedOut = call("getToken")
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(15))
        val later = call("getToken")

        tokenSource.answer(0, "late-token")

        Mockito.verify(timedOut).success(null)
        Mockito.verifyNoMoreInteractions(timedOut)
        // The late answer belongs to the first request, not the one in flight now.
        Mockito.verifyNoInteractions(later)
        tokenSource.answer(1, "fresh-token")
        Mockito.verify(later).success("fresh-token")
    }

    @Test
    fun getToken_sharesOneRequestBetweenConcurrentCalls() {
        setNotificationsEnabled(true)
        tokenSource.answersRightAway = false

        val first = call("getToken")
        val second = call("askForPermission")
        assertEquals(1, tokenSource.callbacks.size)

        tokenSource.answer(0, "fcm-token")

        Mockito.verify(first).success("fcm-token")
        Mockito.verify(second).success("fcm-token")
        // The answer cancelled the timeout, so nothing is answered twice.
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(15))
        Mockito.verifyNoMoreInteractions(first, second)
    }

    @Test
    fun detachingFromEngine_cancelsTheTokenTimeout() {
        setNotificationsEnabled(true)
        tokenSource.answersRightAway = false
        val result = call("getToken")

        plugin.onDetachedFromEngine(flutterBinding)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(15))

        Mockito.verifyNoInteractions(result)
    }

    // MARK: - getOperatingSystemVersion

    @Test
    fun getOperatingSystemVersion_returnsTheShortReleaseVersion() {
        ShadowBuild.setVersionRelease("14")

        val result = call("getOperatingSystemVersion")

        Mockito.verify(result).success("14")
    }

    // MARK: - getLocaleAndTimezone

    @Test
    fun getLocaleAndTimezone_returnsTheLanguageTagRegionAndTimeZoneName() {
        withDeviceLocale(Locale.forLanguageTag("da-DK"), TimeZone.getTimeZone("Europe/Copenhagen")) {
            val result = call("getLocaleAndTimezone")

            Mockito.verify(result).success(
                mapOf("language" to "da-DK", "country" to "DK", "timezone" to "Europe/Copenhagen")
            )
        }
    }

    @Test
    fun getLocaleAndTimezone_keepsTheScriptInTheLanguageTag() {
        withDeviceLocale(Locale.forLanguageTag("zh-Hant-TW"), TimeZone.getTimeZone("Asia/Taipei")) {
            val result = call("getLocaleAndTimezone")

            Mockito.verify(result).success(
                mapOf("language" to "zh-Hant-TW", "country" to "TW", "timezone" to "Asia/Taipei")
            )
        }
    }

    @Test
    fun getLocaleAndTimezone_answersNoCountryForALocaleWithoutRegion() {
        withDeviceLocale(Locale.forLanguageTag("nb"), TimeZone.getTimeZone("Europe/Oslo")) {
            val result = call("getLocaleAndTimezone")

            Mockito.verify(result).success(
                mapOf("language" to "nb", "country" to null, "timezone" to "Europe/Oslo")
            )
        }
    }

    // MARK: - shareState

    @Test
    fun shareState_storesTheIdsForTheNativeSide() {
        val result = call(
            "shareState",
            mapOf("applicationId" to "application-id", "baseUrl" to "https://example.com/", "subscriptionId" to "subscription-id"),
        )

        Mockito.verify(result).success(null)
        assertEquals(
            SharedState("application-id", "https://example.com/", "subscription-id"),
            SharedStateStore(application).read(),
        )
    }

    @Test
    fun shareState_withoutASubscription_removesTheIds() {
        SharedStateStore(application).write(SharedState("application-id", "https://example.com/", "old"))

        val result = call(
            "shareState",
            mapOf("applicationId" to "application-id", "baseUrl" to "https://example.com/", "subscriptionId" to null),
        )

        Mockito.verify(result).success(null)
        assertNull(SharedStateStore(application).read())
    }

    @Test
    fun shareState_withoutTheIds_isAnErrorAndChangesNothing() {
        val state = SharedState("application-id", "https://example.com/", "kept")
        SharedStateStore(application).write(state)

        val result = call("shareState", mapOf("baseUrl" to "https://example.com/", "subscriptionId" to null))

        Mockito.verify(result).error(Mockito.eq("invalid_arguments"), Mockito.anyString(), Mockito.isNull())
        assertEquals(state, SharedStateStore(application).read())
    }

    // MARK: - getPermissionStatus

    @Test
    fun getPermissionStatus_isGrantedWhenNotificationsAreEnabled() {
        setNotificationsEnabled(true)

        Mockito.verify(call("getPermissionStatus")).success("granted")
    }

    @Test
    fun getPermissionStatus_isNotDeterminedBeforeTheFirstPrompt() {
        Mockito.verify(call("getPermissionStatus")).success("notDetermined")
    }

    @Test
    fun getPermissionStatus_isDeniedOnceThePromptWasAnswered() {
        denyPermanently()

        Mockito.verify(call("getPermissionStatus")).success("denied")
    }

    @Test
    fun getPermissionStatus_isDeniedOnceTurnedOffInSettings_evenIfTheSdkNeverPrompted() {
        // E.g. Android 13 granted it on the update from 12, or another plugin asked.
        setNotificationsEnabled(true)
        call("getPermissionStatus")

        setNotificationsEnabled(false)

        Mockito.verify(call("getPermissionStatus")).success("denied")
    }

    @Test
    @Config(sdk = [32])
    fun getPermissionStatus_isDeniedBelowAndroid13WhenTurnedOff() {
        Mockito.verify(call("getPermissionStatus")).success("denied")
    }

    // MARK: - setShowInForeground

    @Test
    fun setShowInForeground_storesTheChoiceForTheMessagingService() {
        val result = call("setShowInForeground", mapOf("show" to false))

        Mockito.verify(result).success(null)
        assertEquals(false, NotificationSettingsStore(application).showInForeground())
    }

    @Test
    fun setShowInForeground_answersAnErrorWhenTheChoiceCantBeSaved() {
        val store = Mockito.mock(NotificationSettingsStore::class.java)
        Mockito.`when`(store.setShowInForeground(false)).thenReturn(false)
        val failingPlugin = NotificationBackendPlugin(tokenSource, createNotificationSettingsStore = { store })
        failingPlugin.onAttachedToEngine(flutterBinding)
        val result = Mockito.mock(MethodChannel.Result::class.java)

        failingPlugin.onMethodCall(MethodCall("setShowInForeground", mapOf("show" to false)), result)

        Mockito.verify(result).error(Mockito.eq("write_failed"), Mockito.anyString(), Mockito.isNull())
    }

    @Test
    fun setShowInForeground_withNull_goesBackToTheDefault() {
        NotificationSettingsStore(application).setShowInForeground(false)

        val result = call("setShowInForeground", mapOf("show" to null))

        Mockito.verify(result).success(null)
        assertNull(NotificationSettingsStore(application).showInForeground())
    }

    // MARK: - Event queue

    private val appOpened = mapOf("event_type" to "app_opened", "occurred_at" to "2026-10-07T11:30:00.000+02:00")

    /** Calls [method] and runs the main looper, where answers from the background are posted. */
    private fun callInBackground(method: String, arguments: Map<String, Any?>? = null): MethodChannel.Result {
        val result = call(method, arguments)
        shadowOf(Looper.getMainLooper()).idle()
        return result
    }

    @Test
    fun queueEvent_addsTheEventAndAnswersItsName() {
        val result = callInBackground(
            "queueEvent",
            mapOf("endpoint" to "devices", "subscriptionId" to "subscription-id", "event" to appOpened),
        )

        val queued = EventQueue(application).pending().single()
        Mockito.verify(result).success(queued.name)
        assertEquals(EventEndpoint.DEVICES, queued.endpoint)
        assertEquals("subscription-id", queued.subscriptionId)
        assertEquals("app_opened", queued.event.getString("event_type"))
    }

    @Test
    fun queueEvent_withAnUnknownEndpoint_isAnErrorAndQueuesNothing() {
        val result = callInBackground("queueEvent", mapOf("endpoint" to "other", "event" to appOpened))

        Mockito.verify(result).error(Mockito.eq("invalid_arguments"), Mockito.anyString(), Mockito.isNull())
        assertTrue(EventQueue(application).pending().isEmpty())
    }

    @Test
    fun queueEvent_thatCantBeSaved_isAnError() {
        val result = callInBackground(
            "queueEvent",
            mapOf("endpoint" to "devices", "event" to mapOf("value" to Double.NaN)),
        )

        Mockito.verify(result).error(Mockito.eq("failed"), Mockito.anyString(), Mockito.isNull())
        assertTrue(EventQueue(application).pending().isEmpty())
    }

    @Test
    fun queueEvent_thatThrows_isAnErrorInsteadOfACrash() {
        // JSONObject refuses a null key with a NullPointerException.
        val result = callInBackground("queueEvent", mapOf("endpoint" to "devices", "event" to mapOf(null to "value")))

        Mockito.verify(result).error(Mockito.eq("failed"), Mockito.any(), Mockito.isNull())
    }

    @Test
    fun pendingEvents_answersTheQueuedEventsOldestFirst() {
        val now = System.currentTimeMillis()
        val first = EventQueue(application, clock = { now })
            .add(EventEndpoint.NOTIFICATIONS, null, JSONObject(mapOf("event_type" to "received")))
        val second = EventQueue(application, clock = { now + 1 })
            .add(EventEndpoint.DEVICES, "subscription-id", JSONObject(appOpened))

        val result = callInBackground("pendingEvents")

        Mockito.verify(result).success(
            listOf(
                mapOf(
                    "name" to first,
                    "endpoint" to "notifications",
                    "subscriptionId" to null,
                    "event" to mapOf("event_type" to "received"),
                ),
                mapOf("name" to second, "endpoint" to "devices", "subscriptionId" to "subscription-id", "event" to appOpened),
            ),
        )
    }

    @Test
    fun removeEvents_deletesTheNamedEvents() {
        val queue = EventQueue(application)
        val sent = queue.add(EventEndpoint.DEVICES, "subscription-id", JSONObject(appOpened))
        val waiting = queue.add(EventEndpoint.DEVICES, "subscription-id", JSONObject(appOpened))

        val result = callInBackground("removeEvents", mapOf("names" to listOf(sent)))

        Mockito.verify(result).success(null)
        assertEquals(listOf(waiting), queue.pending().map { it.name })
    }

    // MARK: - askForPermission

    @Test
    fun askForPermission_skipsPromptsWhenAlreadyEnabled() {
        setNotificationsEnabled(true)

        val result = call("askForPermission")

        Mockito.verify(result).success(null)
        assertNull(shadowOf(activity).lastRequestedPermission)
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun askForPermission_returnsNullWithoutAnActivity() {
        plugin.onDetachedFromActivity()

        val result = call("askForPermission")

        Mockito.verify(result).success(null)
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun askForPermission_requestsPermissionTheFirstTime() {
        val result = call("askForPermission")

        val request = shadowOf(activity).lastRequestedPermission
        assertEquals(listOf(Manifest.permission.POST_NOTIFICATIONS), request.requestedPermissions.toList())
        // Dart keeps waiting until the user answers the system dialog.
        Mockito.verifyNoInteractions(result)

        answerPermissionRequest(granted = true)

        Mockito.verify(result).success(null)
    }

    @Test
    fun askForPermission_returnsNullWhenDenied() {
        val result = call("askForPermission")

        answerPermissionRequest(granted = false)

        Mockito.verify(result).success(null)
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun askForPermission_createsTheChannelWhenAlreadyEnabled() {
        setNotificationsEnabled(true)

        call("askForPermission")

        assertNotNull(notificationManager().getNotificationChannel(NOTIFICATION_CHANNEL_ID))
    }

    @Test
    fun askForPermission_createsTheChannelOnceGranted() {
        call("askForPermission")
        assertNull(notificationManager().getNotificationChannel(NOTIFICATION_CHANNEL_ID))

        answerPermissionRequest(granted = true)

        assertNotNull(notificationManager().getNotificationChannel(NOTIFICATION_CHANNEL_ID))
    }

    @Test
    fun askForPermission_createsNoChannelWhenDenied() {
        call("askForPermission")

        answerPermissionRequest(granted = false)

        assertNull(notificationManager().getNotificationChannel(NOTIFICATION_CHANNEL_ID))
    }

    @Test
    fun askForPermission_sharesOneSystemDialogBetweenConcurrentCalls() {
        val first = call("askForPermission")
        val request = shadowOf(activity).lastRequestedPermission
        val second = call("askForPermission")

        assertSame(request, shadowOf(activity).lastRequestedPermission)

        answerPermissionRequest(granted = false)

        Mockito.verify(first).success(null)
        Mockito.verify(second).success(null)
    }

    @Test
    fun askForPermission_asksAgainAfterTheFirstDenial() {
        call("askForPermission")
        answerPermissionRequest(granted = false)
        val firstRequest = shadowOf(activity).lastRequestedPermission
        // Android offers a second chance after one denial.
        setShouldShowRationale(true)

        call("askForPermission")

        val secondRequest = shadowOf(activity).lastRequestedPermission
        assertNotSame(firstRequest, secondRequest)
        assertEquals(listOf(Manifest.permission.POST_NOTIFICATIONS), secondRequest.requestedPermissions.toList())
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun askForPermission_asksAgainAfterACancelledRequest() {
        val cancelled = call("askForPermission")
        val firstRequest = shadowOf(activity).lastRequestedPermission
        plugin.onRequestPermissionsResult(firstRequest.requestCode, arrayOf(), intArrayOf())
        Mockito.verify(cancelled).success(null)

        call("askForPermission")

        // A cancelled request isn't an answer, so Android may still show its prompt.
        assertNotSame(firstRequest, shadowOf(activity).lastRequestedPermission)
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun askForPermission_remembersTheAnswerAcrossPluginInstances() {
        denyPermanently()
        // Kept out of Auto Backup, so a reinstall starts from "never asked".
        assertTrue(File(application.noBackupFilesDir, "notification_backend_permission_requested").exists())

        plugin = attachedPlugin()
        call("askForPermission")

        assertTrue(latestDialog().isShowing)
    }

    @Test
    fun askForPermission_asksAgainAfterARestartWithoutAnAnswer() {
        call("askForPermission")
        val unanswered = shadowOf(activity).lastRequestedPermission
        setShouldShowRationale(false)

        // The app was killed while the prompt was showing.
        plugin = attachedPlugin()
        call("askForPermission")

        assertNotSame(unanswered, shadowOf(activity).lastRequestedPermission)
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun askForPermission_showsSettingsDialogOncePermanentlyDenied() {
        denyPermanently()
        val deniedRequest = shadowOf(activity).lastRequestedPermission

        val result = call("askForPermission")

        assertSame(deniedRequest, shadowOf(activity).lastRequestedPermission)
        val dialog = latestDialog()
        assertEquals("Notifications are turned off", shadowOf(dialog).title)
        assertEquals(
            "To receive notifications, open Settings and allow notifications for this app.",
            shadowOf(dialog).message,
        )
        assertEquals("Open Settings", dialog.getButton(DialogInterface.BUTTON_POSITIVE).text)
        assertEquals("Not now", dialog.getButton(DialogInterface.BUTTON_NEGATIVE).text)
        // Dart keeps waiting until the dialog is dismissed.
        Mockito.verifyNoInteractions(result)
    }

    @Test
    fun askForPermission_usesTheCustomDialogTexts() {
        denyPermanently()

        call(
            "askForPermission",
            mapOf(
                "settingsTitle" to "Notifikationer er slået fra",
                "settingsMessage" to "Åbn indstillinger",
                "settingsOpenButton" to "Åbn",
                "settingsCancelButton" to "Ikke nu",
            ),
        )

        val dialog = latestDialog()
        assertEquals("Notifikationer er slået fra", shadowOf(dialog).title)
        assertEquals("Åbn indstillinger", shadowOf(dialog).message)
        assertEquals("Åbn", dialog.getButton(DialogInterface.BUTTON_POSITIVE).text)
        assertEquals("Ikke nu", dialog.getButton(DialogInterface.BUTTON_NEGATIVE).text)
    }

    @Test
    fun settingsDialog_opensNotificationSettings() {
        denyPermanently()
        val result = call("askForPermission")

        latestDialog().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()

        val intent = generateSequence { shadowOf(activity).nextStartedActivity }
            .single { it.action == Settings.ACTION_APP_NOTIFICATION_SETTINGS }
        assertEquals(activity.packageName, intent.getStringExtra(Settings.EXTRA_APP_PACKAGE))
        Mockito.verify(result).success(null)
    }

    @Test
    fun settingsDialog_cancelDoesNotOpenSettings() {
        denyPermanently()
        val result = call("askForPermission")

        latestDialog().getButton(DialogInterface.BUTTON_NEGATIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()

        assertTrue(startedActions().none { it == Settings.ACTION_APP_NOTIFICATION_SETTINGS })
        Mockito.verify(result).success(null)
    }

    @Test
    fun settingsDialog_isSharedBetweenConcurrentCalls() {
        denyPermanently()

        val first = call("askForPermission")
        val second = call("askForPermission")

        assertEquals(1, ShadowDialog.getShownDialogs().size)
        latestDialog().getButton(DialogInterface.BUTTON_NEGATIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()
        Mockito.verify(first).success(null)
        Mockito.verify(second).success(null)
    }

    @Test
    fun settingsDialog_isClosedWhenTheActivityIsRecreated() {
        denyPermanently()
        val result = call("askForPermission")
        val dialog = latestDialog()

        plugin.onDetachedFromActivityForConfigChanges()
        shadowOf(Looper.getMainLooper()).idle()

        assertFalse(dialog.isShowing)
        Mockito.verify(result).success(null)
        Mockito.verifyNoMoreInteractions(result)
    }

    @Test
    fun settingsDialog_isClosedWhenTheActivityGoesAway() {
        denyPermanently()
        val result = call("askForPermission")
        val dialog = latestDialog()

        plugin.onDetachedFromActivity()
        shadowOf(Looper.getMainLooper()).idle()

        assertFalse(dialog.isShowing)
        Mockito.verify(result).success(null)
        Mockito.verifyNoMoreInteractions(result)
    }

    @Test
    fun settingsDialog_fallsBackToTheAppDetailsScreen() {
        denyPermanently()
        val result = call("askForPermission")
        shadowOf(application).checkActivities(true)
        val appDetails = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
            .setData(Uri.fromParts("package", activity.packageName, null))
        shadowOf(application.packageManager).addResolveInfoForIntent(appDetails, settingsActivity())

        latestDialog().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()

        val started = startedActions()
        assertTrue(Settings.ACTION_APPLICATION_DETAILS_SETTINGS in started)
        assertFalse(Settings.ACTION_APP_NOTIFICATION_SETTINGS in started)
        Mockito.verify(result).success(null)
    }

    @Test
    fun settingsDialog_survivesNoSettingsScreenAtAll() {
        denyPermanently()
        val result = call("askForPermission")
        shadowOf(application).checkActivities(true)

        latestDialog().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()

        Mockito.verify(result).success(null)
    }

    @Test
    @Config(sdk = [24])
    fun settingsDialog_opensTheAppDetailsBeforeAndroid8() {
        val result = call("askForPermission")

        latestDialog().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        shadowOf(Looper.getMainLooper()).idle()

        val intent = generateSequence { shadowOf(activity).nextStartedActivity }
            .single { it.action == Settings.ACTION_APPLICATION_DETAILS_SETTINGS }
        assertEquals(Uri.fromParts("package", activity.packageName, null), intent.data)
        Mockito.verify(result).success(null)
    }

    @Test
    fun settingsDialog_followsTheSystemDarkMode() {
        val dark = Configuration().apply { uiMode = Configuration.UI_MODE_NIGHT_YES }
        val light = Configuration().apply { uiMode = Configuration.UI_MODE_NIGHT_NO }

        assertEquals(android.R.style.Theme_DeviceDefault_Dialog_Alert, settingsDialogTheme(dark))
        assertEquals(android.R.style.Theme_DeviceDefault_Light_Dialog_Alert, settingsDialogTheme(light))
    }

    @Test
    fun askForPermission_showsSettingsDialogWhenTheAppTargetsBelowAndroid13() {
        // Android ignores the permission request from such an app and prompts on its own.
        application.applicationInfo.targetSdkVersion = Build.VERSION_CODES.S_V2

        val result = call("askForPermission")

        assertNull(shadowOf(activity).lastRequestedPermission)
        assertTrue(latestDialog().isShowing)
        Mockito.verifyNoInteractions(result)
        // Creating it would make Android show its own prompt on top of the dialog.
        assertNull(notificationManager().getNotificationChannel(NOTIFICATION_CHANNEL_ID))
    }

    @Test
    @Config(sdk = [32])
    fun askForPermission_showsSettingsDialogBeforeAndroid13() {
        // There's no runtime permission before Android 13, so disabled means turned off in Settings.
        val result = call("askForPermission")

        assertNull(shadowOf(activity).lastRequestedPermission)
        assertTrue(latestDialog().isShowing)
        Mockito.verifyNoInteractions(result)
    }

    // MARK: - Lifecycle

    @Test
    fun permissionResult_ignoresOtherRequestCodes() {
        val result = call("askForPermission")

        val handled = plugin.onRequestPermissionsResult(
            1,
            arrayOf(Manifest.permission.CAMERA),
            intArrayOf(PackageManager.PERMISSION_GRANTED),
        )

        assertFalse(handled)
        Mockito.verifyNoInteractions(result)
    }

    @Test
    fun configChange_keepsWaitingForThePermissionAnswer() {
        tokenSource.token = "fcm-token"
        val result = call("askForPermission")
        val request = shadowOf(activity).lastRequestedPermission

        plugin.onDetachedFromActivityForConfigChanges()
        Mockito.verifyNoInteractions(result)
        Mockito.verify(activityBinding).removeRequestPermissionsResultListener(plugin)

        val recreatedBinding = bindingFor(activity)
        plugin.onReattachedToActivityForConfigChanges(recreatedBinding)
        Mockito.verify(recreatedBinding).addRequestPermissionsResultListener(plugin)
        plugin.onRequestPermissionsResult(
            request.requestCode,
            request.requestedPermissions,
            intArrayOf(PackageManager.PERMISSION_GRANTED),
        )

        Mockito.verify(result).success("fcm-token")
    }

    @Test
    fun detachingFromActivity_resolvesPendingRequests() {
        val result = call("askForPermission")

        plugin.onDetachedFromActivity()

        Mockito.verify(result).success(null)
        Mockito.verify(activityBinding).removeRequestPermissionsResultListener(plugin)
    }

    @Test
    fun detachingFromEngine_dropsPendingPermissionRequests() {
        val result = call("askForPermission")

        plugin.onDetachedFromEngine(flutterBinding)
        answerPermissionRequest(granted = true)
        plugin.onDetachedFromActivity()

        Mockito.verifyNoInteractions(result)
    }

    @Test
    fun detachingFromEngine_closesTheSettingsDialogWithoutAnswering() {
        denyPermanently()
        val result = call("askForPermission")
        val dialog = latestDialog()

        plugin.onDetachedFromEngine(flutterBinding)
        shadowOf(Looper.getMainLooper()).idle()
        plugin.onDetachedFromActivity()

        assertFalse(dialog.isShowing)
        Mockito.verifyNoInteractions(result)
    }

    @Test
    fun attachingToActivity_listensForPermissionResults() {
        Mockito.verify(activityBinding).addRequestPermissionsResultListener(plugin)
    }

    // MARK: - Opened

    @Test
    fun attaching_reportsATapThatStartedTheApp() {
        plugin.onDetachedFromActivity()
        activity.intent = tapIntent()

        plugin.onAttachedToActivity(activityBinding)

        assertEquals(listOf(listOf("opened")), transport.eventTypes)
        val event = transport.requests.single().second.getJSONArray("events").getJSONObject(0)
        assertEquals(notificationId, event.getString("notification_id"))
        Mockito.verify(activityBinding, Mockito.atLeastOnce()).addOnNewIntentListener(plugin)
    }

    @Test
    fun newIntent_reportsATapWhileTheAppRuns_andLeavesTheIntentToOthers() {
        val handled = plugin.onNewIntent(tapIntent())

        assertFalse(handled)
        assertEquals(listOf(listOf("opened")), transport.eventTypes)
    }

    @Test
    fun reattachingAfterAConfigChange_doesntReportTheSameTapAgain() {
        plugin.onDetachedFromActivity()
        activity.intent = tapIntent()
        val tapBinding = bindingFor(activity)
        plugin.onAttachedToActivity(tapBinding)

        plugin.onDetachedFromActivityForConfigChanges()
        plugin.onReattachedToActivityForConfigChanges(bindingFor(activity))

        assertEquals(1, transport.requests.size)
        Mockito.verify(tapBinding).removeOnNewIntentListener(plugin)
    }

    @Test
    fun reopeningFromRecents_doesntReportTheOldTapAgain() {
        plugin.onDetachedFromActivity()
        activity.intent = tapIntent().addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY)

        plugin.onAttachedToActivity(activityBinding)

        assertTrue(transport.requests.isEmpty())
    }

    @Test
    fun anIntentThatIsntATap_reportsNothing() {
        plugin.onNewIntent(Intent(Intent.ACTION_MAIN))
        plugin.onNewIntent(tapIntent("id-1"))

        assertTrue(transport.requests.isEmpty())
        assertTrue(EventQueue(application).pending().isEmpty())
    }

    // MARK: - Helpers

    private fun tapIntent(id: String = notificationId) = Intent(Intent.ACTION_MAIN).putExtra(EXTRA_NOTIFICATION_ID, id)

    /** A plugin attached to the engine and the activity, using [tokenSource] for tokens. */
    private fun attachedPlugin(): NotificationBackendPlugin {
        val newPlugin = NotificationBackendPlugin(
            tokenSource,
            backgroundExecutor = { task -> task.run() },
            reportExecutor = { task -> task.run() },
            createEventReporter = { context ->
                EventReporter(EventQueue(context), SharedStateStore(context), EventSender(transport))
            },
        )
        newPlugin.onAttachedToEngine(flutterBinding)
        newPlugin.onAttachedToActivity(activityBinding)
        return newPlugin
    }

    private fun settingsActivity() = ResolveInfo().apply {
        activityInfo = ActivityInfo().apply {
            packageName = "com.android.settings"
            name = "com.android.settings.AppDetails"
        }
    }

    private fun bindingFor(activity: Activity): ActivityPluginBinding {
        val binding = Mockito.mock(ActivityPluginBinding::class.java)
        Mockito.`when`(binding.activity).thenReturn(activity)
        return binding
    }

    /** Runs [block] with the JVM's default locale and time zone set, restoring them after. */
    private fun withDeviceLocale(locale: Locale, timeZone: TimeZone, block: () -> Unit) {
        val previousLocale = Locale.getDefault()
        val previousTimeZone = TimeZone.getDefault()
        Locale.setDefault(locale)
        TimeZone.setDefault(timeZone)
        try {
            block()
        } finally {
            Locale.setDefault(previousLocale)
            TimeZone.setDefault(previousTimeZone)
        }
    }

    private fun call(method: String, arguments: Map<String, Any?>? = null): MethodChannel.Result {
        val result = Mockito.mock(MethodChannel.Result::class.java)
        plugin.onMethodCall(MethodCall(method, arguments), result)
        return result
    }

    /** Answers the last permission request the way the system would after the user taps. */
    private fun answerPermissionRequest(granted: Boolean) {
        val request = shadowOf(activity).lastRequestedPermission
        val grant = if (granted) PackageManager.PERMISSION_GRANTED else PackageManager.PERMISSION_DENIED
        plugin.onRequestPermissionsResult(
            request.requestCode,
            request.requestedPermissions,
            IntArray(request.requestedPermissions.size) { grant },
        )
    }

    /** Asks and denies once; with no rationale, Android won't show its prompt again. */
    private fun denyPermanently() {
        call("askForPermission")
        answerPermissionRequest(granted = false)
        setShouldShowRationale(false)
    }

    private fun setNotificationsEnabled(enabled: Boolean) {
        shadowOf(notificationManager()).setNotificationsEnabled(enabled)
    }

    private fun notificationManager() =
        application.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun setShouldShowRationale(show: Boolean) {
        shadowOf(application.packageManager)
            .setShouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS, show)
    }

    /** Robolectric records permission requests as started activities too, so look at all of them. */
    private fun startedActions(): List<String?> =
        generateSequence { shadowOf(activity).nextStartedActivity }.map { it.action }.toList()

    private fun latestDialog(): AlertDialog = ShadowAlertDialog.getLatestAlertDialog() as AlertDialog
}

/**
 * Stands in for FCM: answers every fetch with [token] right away, or, with
 * [answersRightAway] off, keeps the callbacks for the test to [answer].
 */
private class FakeTokenSource : TokenSource {
    var token: String? = null
    var answersRightAway = true
    val callbacks = mutableListOf<(String?) -> Unit>()

    override fun fetchToken(callback: (String?) -> Unit) {
        callbacks.add(callback)
        if (answersRightAway) callback(token)
    }

    /** Answers the fetch at [index], in the order they were made, with [token]. */
    fun answer(index: Int, token: String?) = callbacks[index](token)
}
