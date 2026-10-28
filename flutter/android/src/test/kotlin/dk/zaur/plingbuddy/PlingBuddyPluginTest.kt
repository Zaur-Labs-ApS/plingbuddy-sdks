package dk.zaur.plingbuddy

import android.app.Activity
import android.content.Intent
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull

// The plugin only translates between Flutter's channels and the SDK's bridge,
// so these tests run the real SDK behind it and check what comes out of the
// channels. The SDK is never initialized here.
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class PlingBuddyPluginTest {
    private class RecordingResult : MethodChannel.Result {
        val answers = mutableListOf<Pair<String?, Any?>>()
        override fun success(result: Any?) { answers += null to result }
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) { answers += errorCode to errorMessage }
        override fun notImplemented() { answers += "notImplemented" to null }
    }

    private class RecordingSink : EventChannel.EventSink {
        val events = mutableListOf<Any?>()
        override fun success(event: Any?) { events += event }
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {}
        override fun endOfStream() {}
    }

    private val engines = mutableListOf<Pair<PlingBuddyPlugin, FlutterPlugin.FlutterPluginBinding>>()

    /** A plugin attached to an engine of its own, as each Flutter engine has. */
    private fun attachedPlugin(): PlingBuddyPlugin {
        val plugin = PlingBuddyPlugin()
        val binding = mock(FlutterPlugin.FlutterPluginBinding::class.java)
        `when`(binding.applicationContext).thenReturn(RuntimeEnvironment.getApplication())
        `when`(binding.binaryMessenger).thenReturn(mock(io.flutter.plugin.common.BinaryMessenger::class.java))
        plugin.onAttachedToEngine(binding)
        engines += plugin to binding
        return plugin
    }

    @After
    fun detachEngines() = engines.forEach { (plugin, binding) -> plugin.onDetachedFromEngine(binding) }

    private fun PlingBuddyPlugin.run(command: String, argumentsJson: String = "{}"): Pair<String?, Any?> {
        val result = RecordingResult()
        onMethodCall(MethodCall(command, argumentsJson), result)
        shadowOf(Looper.getMainLooper()).idle()
        return result.answers.single()
    }

    @Test
    fun aCommandAnswersTheBridgesJsonOrItsErrorCode() {
        val plugin = attachedPlugin()

        assertEquals(null to "\"notDetermined\"", plugin.run("permissionStatus"))
        assertEquals("not_implemented", plugin.run("noSuchCommand").first)
        assertEquals("malformed_arguments", plugin.run("login", "{}").first)
    }

    @Test
    fun theBridgesEventsReachTheListenerAsNameAndPayload() {
        val plugin = attachedPlugin()
        val sink = RecordingSink()
        plugin.onListen(null, sink)

        plugin.run("logout")

        val (name, payloadJson) = sink.events.last() as List<*>
        assertEquals("error", name)
        assertEquals("not_initialized", JSONObject(payloadJson as String).getString("code"))
    }

    @Test
    fun theFirstEngineToListenKeepsTheEventsUntilItStops() {
        val uiEngine = attachedPlugin()
        val backgroundEngine = attachedPlugin()
        val uiSink = RecordingSink()
        val backgroundSink = RecordingSink()
        uiEngine.onListen(null, uiSink)
        backgroundEngine.onListen(null, backgroundSink)

        backgroundEngine.run("logout")
        val delivered = uiSink.events.size to backgroundSink.events.size
        engines.first().let { (plugin, binding) -> plugin.onDetachedFromEngine(binding) }
        backgroundEngine.run("logout")

        assertEquals(1 to 0, delivered)
        assertEquals(1, backgroundSink.events.size, "the next engine takes over")
    }

    @Test
    fun aTapThatStartsOrReachesTheActivityGoesToTheSdk() {
        val plugin = attachedPlugin()
        val launchTap = Intent().putExtra(TAP_EXTRA, "8f0c3b2e-1d4a-4c6e-9b7a-2f5e8d1c0a93")
        val activity = Robolectric.buildActivity(Activity::class.java, launchTap).get()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(activity)

        plugin.onAttachedToActivity(binding)
        val laterTap = Intent().putExtra(TAP_EXTRA, "0b1e6f4a-7c2d-4e8b-a3f9-5d6c7e8f9a01")
        val passedOn = plugin.onNewIntent(laterTap)

        // The SDK removes the extra once it has taken the tap.
        assertNull(activity.intent.getStringExtra(TAP_EXTRA))
        assertNull(laterTap.getStringExtra(TAP_EXTRA))
        assertFalse(passedOn)
    }

    private companion object {
        const val TAP_EXTRA = "dk.zaur.plingbuddy.notification_id"
    }
}
