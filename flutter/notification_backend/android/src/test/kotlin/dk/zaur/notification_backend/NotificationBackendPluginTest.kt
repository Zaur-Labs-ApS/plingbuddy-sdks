package dk.zaur.notification_backend

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.app.Application
import android.app.NotificationManager
import android.content.Context
import android.content.DialogInterface
import android.content.pm.PackageManager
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
import java.io.File
import java.time.Duration
import kotlin.test.assertEquals
import kotlin.test.assertFalse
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
    private lateinit var plugin: NotificationBackendPlugin

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
        activity = Robolectric.buildActivity(Activity::class.java).setup().get()

        flutterBinding = Mockito.mock(FlutterPlugin.FlutterPluginBinding::class.java)
        Mockito.`when`(flutterBinding.applicationContext).thenReturn(application)
        Mockito.`when`(flutterBinding.binaryMessenger).thenReturn(Mockito.mock(BinaryMessenger::class.java))

        activityBinding = bindingFor(activity)
        tokenSource = FakeTokenSource()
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
    fun attachingToActivity_listensForPermissionResults() {
        Mockito.verify(activityBinding).addRequestPermissionsResultListener(plugin)
    }

    // MARK: - Helpers

    /** A plugin attached to the engine and the activity, using [tokenSource] for tokens. */
    private fun attachedPlugin(): NotificationBackendPlugin {
        val newPlugin = NotificationBackendPlugin(tokenSource)
        newPlugin.onAttachedToEngine(flutterBinding)
        newPlugin.onAttachedToActivity(activityBinding)
        return newPlugin
    }

    private fun bindingFor(activity: Activity): ActivityPluginBinding {
        val binding = Mockito.mock(ActivityPluginBinding::class.java)
        Mockito.`when`(binding.activity).thenReturn(activity)
        return binding
    }

    private fun call(method: String, arguments: Map<String, String>? = null): MethodChannel.Result {
        val result = Mockito.mock(MethodChannel.Result::class.java)
        plugin.onMethodCall(MethodCall(method, arguments), result)
        return result
    }

    /// Answers the last permission request the way the system would after the user taps.
    private fun answerPermissionRequest(granted: Boolean) {
        val request = shadowOf(activity).lastRequestedPermission
        val grant = if (granted) PackageManager.PERMISSION_GRANTED else PackageManager.PERMISSION_DENIED
        plugin.onRequestPermissionsResult(
            request.requestCode,
            request.requestedPermissions,
            IntArray(request.requestedPermissions.size) { grant },
        )
    }

    /// Asks and denies once; with no rationale, Android won't show its prompt again.
    private fun denyPermanently() {
        call("askForPermission")
        answerPermissionRequest(granted = false)
        setShouldShowRationale(false)
    }

    private fun setNotificationsEnabled(enabled: Boolean) {
        val manager = application.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        shadowOf(manager).setNotificationsEnabled(enabled)
    }

    private fun setShouldShowRationale(show: Boolean) {
        shadowOf(application.packageManager)
            .setShouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS, show)
    }

    /// Robolectric records permission requests as started activities too, so look at all of them.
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
