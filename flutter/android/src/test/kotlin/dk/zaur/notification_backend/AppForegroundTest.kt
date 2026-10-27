package dk.zaur.notification_backend

import android.app.ActivityManager
import android.app.ActivityManager.RunningAppProcessInfo
import android.app.Application
import android.app.KeyguardManager
import android.content.Context
import android.os.Process
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import kotlin.test.assertFalse
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class AppForegroundTest {
    private lateinit var application: Application

    @Before
    fun setUp() {
        application = RuntimeEnvironment.getApplication()
    }

    @Test
    fun isAppInForeground_whenTheAppsProcessIsInTheForeground() {
        setProcess(Process.myPid(), RunningAppProcessInfo.IMPORTANCE_FOREGROUND)

        assertTrue(isAppInForeground(application))
    }

    @Test
    fun isNotInForeground_whenTheProcessIsInTheBackground() {
        setProcess(Process.myPid(), RunningAppProcessInfo.IMPORTANCE_CACHED)

        assertFalse(isAppInForeground(application))
    }

    @Test
    fun isNotInForeground_whenOnlyAnotherProcessIsInTheForeground() {
        setProcess(Process.myPid() + 1, RunningAppProcessInfo.IMPORTANCE_FOREGROUND)

        assertFalse(isAppInForeground(application))
    }

    @Test
    fun isNotInForeground_whileTheScreenIsLocked() {
        setProcess(Process.myPid(), RunningAppProcessInfo.IMPORTANCE_FOREGROUND)
        val keyguardManager = application.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
        shadowOf(keyguardManager).setKeyguardLocked(true)

        assertFalse(isAppInForeground(application))
    }

    private fun setProcess(processId: Int, importance: Int) {
        val activityManager = application.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val process = RunningAppProcessInfo().apply {
            pid = processId
            this.importance = importance
        }
        shadowOf(activityManager).setProcesses(listOf(process))
    }
}
