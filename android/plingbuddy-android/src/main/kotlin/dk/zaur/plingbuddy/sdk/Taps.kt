package dk.zaur.plingbuddy.sdk

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.os.Bundle
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Reports `opened` when the app is opened by a tap on one of the SDK's
 * notifications. The tap intent carries the notification id; it's removed
 * once reported, so a recreated activity handing over the same intent doesn't
 * report it again.
 */
internal object Taps {
    private val registered = AtomicBoolean(false)

    /**
     * Reports `opened` for [intent] if it's a tap on one of the SDK's
     * notifications, off the main thread. Skips the intent Android replays
     * when the app is reopened from Recents after its process died, and an
     * intent without the SDK's [TapKey]: the launch activity is exported, so
     * another app can start it with a made-up notification id.
     */
    fun handleIntent(context: Context, intent: Intent?) {
        if (intent == null) return
        val (notificationId, tapKey) = try {
            intent.getStringExtra(EXTRA_NOTIFICATION_ID) to intent.getStringExtra(EXTRA_TAP_KEY)
        } catch (error: RuntimeException) {
            // Another app can start the exported launch activity with extras Android can't
            // unparcel (BadParcelableException up to Android 12); that's no tap of ours, and
            // it runs in every activity's lifecycle, so it must not crash the app.
            null to null
        }
        if (notificationId == null) return
        intent.removeExtra(EXTRA_NOTIFICATION_ID)
        intent.removeExtra(EXTRA_TAP_KEY)
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        if (tapKey == null || tapKey != TapKey.get(context)) return
        val event = notificationEvent(notificationId, NotificationEventType.OPENED, System.currentTimeMillis()) ?: return
        EventReporter(context).reportInBackground(EventEndpoint.NOTIFICATIONS, event)
    }

    /**
     * Looks at every activity's intent when it's created and resumed, which
     * covers a tap that starts the app and, for an app that calls `setIntent`
     * in `onNewIntent`, a tap while it runs. Wrappers and other apps call
     * [PlingBuddy.handleIntent] from `onNewIntent`.
     */
    fun register(application: Application) {
        if (!registered.compareAndSet(false, true)) return
        application.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = handleIntent(activity, activity.intent)
            override fun onActivityResumed(activity: Activity) = handleIntent(activity, activity.intent)
            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        })
    }
}
