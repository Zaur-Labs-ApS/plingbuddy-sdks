package dk.zaur.plingbuddy

import android.content.Context
import android.content.Intent
import dk.zaur.plingbuddy.sdk.Bridge
import dk.zaur.plingbuddy.sdk.PlingBuddy
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * The Android side of the `plingbuddy` plugin, a translation layer over the
 * PlingBuddy Android SDK's [Bridge] (`spec/bridge.md`):
 * - the method channel `plingbuddy` runs each method as the bridge command of
 *   the same name, with JSON text as arguments and result;
 * - the event channel `plingbuddy/events` delivers the bridge's events as
 *   `[name, payloadJson]`, to one engine at a time (see [listening]);
 * - taps on the SDK's notifications that open the Flutter activity are passed
 *   to [PlingBuddy.handleIntent].
 *
 * Everything else, the notifications included, is the SDK's.
 */
class PlingBuddyPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    ActivityAware,
    PluginRegistry.NewIntentListener {

    private lateinit var context: Context
    private lateinit var commands: MethodChannel
    private lateinit var events: EventChannel
    private var activityBinding: ActivityPluginBinding? = null
    private var sink: EventChannel.EventSink? = null

    private val bridge: Bridge get() = Bridge.shared(context)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        commands = MethodChannel(binding.binaryMessenger, "plingbuddy").also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, "plingbuddy/events").also { it.setStreamHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        commands.setMethodCallHandler(null)
        events.setStreamHandler(null)
        onCancel(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        bridge.handle(call.method, call.arguments as? String ?: "{}") { resultJson, code, message ->
            if (code != null) result.error(code, message, null) else result.success(resultJson)
        }
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        // A hot restart listens again with a new sink.
        this.sink = sink
        if (this !in listening) listening.add(this)
        giveListenerToOldest()
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        if (listening.remove(this)) giveListenerToOldest()
    }

    /**
     * The bridge has one listener per process, but every engine (a background
     * isolate's too) has its own plugin. The oldest listening engine, usually
     * the app's UI, keeps it, so a later engine can't take the identity token
     * requests away from the isolate whose provider answers them. When it
     * stops, the next one takes over; with none left, the bridge buffers.
     */
    private fun giveListenerToOldest() {
        val owner = listening.firstOrNull()
        bridge.setEventListener(owner?.let { plugin ->
            Bridge.EventListener { name, payloadJson -> plugin.sink?.success(listOf(name, payloadJson)) }
        })
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addOnNewIntentListener(this)
        // A tap while the app wasn't running starts the activity with the tap's intent.
        PlingBuddy.handleIntent(context, binding.activity.intent)
    }

    /** A tap while the activity runs. Returns false, so the app and other plugins still get the intent. */
    override fun onNewIntent(intent: Intent): Boolean {
        PlingBuddy.handleIntent(context, intent)
        return false
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding = null
    }

    private companion object {
        /** The plugins whose engine listens for events, oldest first. Flutter calls in on the main thread only. */
        val listening = mutableListOf<PlingBuddyPlugin>()
    }
}
