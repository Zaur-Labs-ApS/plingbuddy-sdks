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
 *   `[name, payloadJson]`;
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
    private var isListening = false

    private val bridge: Bridge get() = Bridge.shared(context)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        commands = MethodChannel(binding.binaryMessenger, "plingbuddy").also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, "plingbuddy/events").also { it.setStreamHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        commands.setMethodCallHandler(null)
        events.setStreamHandler(null)
        // The bridge buffers what comes next for the engine that listens again.
        if (isListening) onCancel(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        bridge.handle(call.method, call.arguments as? String ?: "{}") { resultJson, code, message ->
            if (code != null) result.error(code, message, null) else result.success(resultJson)
        }
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        isListening = true
        bridge.setEventListener { name, payloadJson -> sink.success(listOf(name, payloadJson)) }
    }

    override fun onCancel(arguments: Any?) {
        isListening = false
        bridge.setEventListener(null)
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
}
