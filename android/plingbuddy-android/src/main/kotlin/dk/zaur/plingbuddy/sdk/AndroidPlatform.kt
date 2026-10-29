package dk.zaur.plingbuddy.sdk

import android.app.ActivityManager
import android.app.Application
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.LocaleList
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import com.google.firebase.messaging.FirebaseMessaging
import kotlinx.coroutines.CompletableDeferred
import java.io.File
import java.io.IOException
import java.util.TimeZone

/**
 * The brain's [DevicePlatform] on Android: FCM tokens, the notification
 * permission, the app's and the OS's versions, the device's locale and the
 * process lifecycle.
 */
internal class AndroidPlatform(
    private val context: Context,
    private val tokenSource: TokenSource = FirebaseTokenSource,
) : DevicePlatform {
    override val provider = "firebase"
    override val operatingSystem = "android"

    private val lock = Any()
    private var tokenFetch: CompletableDeferred<String?>? = null
    private var tokenFetchStartedAt = 0L

    override fun permissionStatus(): PermissionStatus = NotificationPermission.status(context)

    /**
     * Asks FCM for the token. Calls made while a request is in flight wait for
     * it instead of starting another. FCM never answers while offline, so a
     * request older than the brain's 15 s timeout is replaced by a new one.
     */
    override suspend fun pushToken(): String? {
        val fetch = synchronized(lock) {
            val current = tokenFetch
            if (current != null && SystemClock.elapsedRealtime() - tokenFetchStartedAt < STALE_TOKEN_FETCH_MILLIS) {
                current
            } else {
                CompletableDeferred<String?>().also { started ->
                    tokenFetch = started
                    tokenFetchStartedAt = SystemClock.elapsedRealtime()
                    tokenSource.fetchToken { token ->
                        synchronized(lock) { if (tokenFetch === started) tokenFetch = null }
                        started.complete(token)
                    }
                }
            }
        }
        return fetch.await()
    }

    override suspend fun askForPermission(settingsPrompt: SettingsPrompt?): PermissionStatus =
        PermissionPrompter.ask(context, settingsPrompt)

    @Suppress("DEPRECATION")
    override fun appVersion(): String = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName.orEmpty()
    } catch (error: Exception) {
        ""
    }

    override fun operatingSystemVersion(): String = Build.VERSION.RELEASE.orEmpty()

    override fun apnsEnvironment(): String? = null

    override fun deviceLocale(): DeviceLocale {
        val locale = LocaleList.getDefault()[0]
        return DeviceLocale(
            language = locale?.toLanguageTag()?.takeUnless { it == "und" },
            region = locale?.country?.ifBlank { null },
            timezone = TimeZone.getDefault().id,
        )
    }

    /**
     * The process's `ProcessLifecycleOwner`: `ON_START` is a foreground and
     * `ON_STOP` a background. An observer added after the start gets
     * `ON_START` replayed, so a late `initialize` still sees the foreground.
     */
    override fun startLifecycle(onForeground: () -> Unit, onBackground: () -> Unit) {
        val observer = object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = onForeground()
            override fun onStop(owner: LifecycleOwner) = onBackground()
        }
        val register = { ProcessLifecycleOwner.get().lifecycle.addObserver(observer) }
        if (Looper.myLooper() == Looper.getMainLooper()) register() else Handler(Looper.getMainLooper()).post(register)
    }

    /** The device anchor: `ANDROID_ID`, which stays on the device and is never sent. */
    fun anchor(): String? = Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID)

    private companion object {
        const val STALE_TOKEN_FETCH_MILLIS = 15_000L
    }
}

/**
 * Fetches this device's push token. Calls back once with the token, or null if
 * fetching failed, though it may also never call back: FCM doesn't while offline.
 */
internal fun interface TokenSource {
    fun fetchToken(callback: (String?) -> Unit)
}

/** Fetches the FCM token from Firebase Cloud Messaging. */
internal object FirebaseTokenSource : TokenSource {
    override fun fetchToken(callback: (String?) -> Unit) {
        try {
            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                if (task.isSuccessful) {
                    callback(task.result)
                } else {
                    Log.w(TAG, "Failed to fetch the FCM token: ${task.exception?.javaClass?.simpleName}")
                    callback(null)
                }
            }
        } catch (error: Exception) {
            Log.w(TAG, "Could not ask Firebase for a token; is google-services.json set up in the app?")
            callback(null)
        }
    }

    private const val TAG = "plingbuddy"
}

/**
 * Reads the notification permission, telling "never asked" from "denied" with
 * marker files in `noBackupFilesDir`: Auto Backup would restore a
 * SharedPreferences flag after a reinstall, when the prompt can show again.
 */
internal object NotificationPermission {
    private const val TAG = "plingbuddy"
    private const val REQUESTED_MARKER = "plingbuddy_permission_requested"
    private const val WERE_ENABLED_MARKER = "plingbuddy_notifications_were_enabled"

    /**
     * `granted` while notifications are enabled; `notDetermined` while
     * Android 13+ can still show its first prompt; otherwise `denied`.
     * Notifications that were enabled once and are off now read as `denied`,
     * also when the SDK never prompted: Android 13 grants the permission
     * itself to an app updated from 12, and the switch-off must be reported.
     */
    fun status(context: Context): PermissionStatus = when {
        areEnabled(context) -> {
            createMarker(context, WERE_ENABLED_MARKER)
            PermissionStatus.GRANTED
        }
        hasRuntimePermission(context) && !marker(context, REQUESTED_MARKER).exists() && !marker(context, WERE_ENABLED_MARKER).exists() ->
            PermissionStatus.NOT_DETERMINED
        else -> PermissionStatus.DENIED
    }

    fun areEnabled(context: Context): Boolean = NotificationManagerCompat.from(context).areNotificationsEnabled()

    /**
     * Whether the app can request `POST_NOTIFICATIONS`: Android 13+ and a host
     * app targeting 13+. For an app targeting 12L or lower, Android ignores the
     * request and prompts on its own when the first channel is created.
     */
    fun hasRuntimePermission(context: Context): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.applicationInfo.targetSdkVersion >= Build.VERSION_CODES.TIRAMISU

    fun wasRequested(context: Context): Boolean = marker(context, REQUESTED_MARKER).exists()

    /** Marks that the user answered the prompt at least once; only for a non-empty result, since an empty one was cancelled. */
    fun rememberRequested(context: Context) = createMarker(context, REQUESTED_MARKER)

    private fun marker(context: Context, name: String) = File(context.noBackupFilesDir, name)

    private fun createMarker(context: Context, name: String) {
        val marker = marker(context, name)
        if (marker.exists()) return
        try {
            marker.createNewFile()
        } catch (error: IOException) {
            Log.w(TAG, "Could not write the $name marker")
        }
    }
}

/**
 * Whether this is the app's main process. `Application.onCreate` runs in every
 * process of the app, and only the main one may run the brain.
 */
internal fun isMainProcess(context: Context): Boolean {
    val processName = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        Application.getProcessName()
    } else {
        val activityManager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        activityManager.runningAppProcesses.orEmpty().firstOrNull { it.pid == Process.myPid() }?.processName
    }
    return processName == null || processName == context.applicationInfo.processName
}
