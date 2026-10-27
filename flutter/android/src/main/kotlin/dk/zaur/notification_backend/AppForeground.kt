package dk.zaur.notification_backend

import android.app.ActivityManager
import android.app.ActivityManager.RunningAppProcessInfo
import android.app.KeyguardManager
import android.content.Context
import android.os.Process

/**
 * Whether the app is in the foreground: one of its activities is visible and
 * the screen isn't locked. This is the check FCM itself uses before showing a
 * notification. It asks the system rather than tracking activities, so it's
 * also right in a process the messaging service started, with no Flutter
 * engine and no activity callbacks.
 */
internal fun isAppInForeground(context: Context): Boolean {
    val keyguardManager = context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
    if (keyguardManager.isKeyguardLocked) return false
    val activityManager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
    val processId = Process.myPid()
    // Since Android 5.1 this lists only the app's own processes.
    return activityManager.runningAppProcesses.orEmpty().any {
        it.pid == processId && it.importance == RunningAppProcessInfo.IMPORTANCE_FOREGROUND
    }
}
