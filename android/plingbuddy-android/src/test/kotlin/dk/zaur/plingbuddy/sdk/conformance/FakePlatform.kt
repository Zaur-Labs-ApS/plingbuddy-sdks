package dk.zaur.plingbuddy.sdk.conformance

import dk.zaur.plingbuddy.sdk.DeviceLocale
import dk.zaur.plingbuddy.sdk.DevicePlatform
import dk.zaur.plingbuddy.sdk.PermissionStatus
import dk.zaur.plingbuddy.sdk.SettingsPrompt
import dk.zaur.plingbuddy.sdk.optStringOrNull
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import org.json.JSONObject

/** The device the scenarios describe (`spec/conformance/README.md`, *given.platform*). */
internal class FakePlatform(given: JSONObject?) : DevicePlatform {
    override val provider = "firebase"
    override val operatingSystem = "android"

    var inForeground = true
    var anchor: String? = "device-a"
    private var permission = PermissionStatus.NOT_DETERMINED
    private var promptAnswer = PermissionStatus.GRANTED
    private var token: String? = "push-token-1"

    /** Milliseconds before the token source answers, or null for never. */
    private var tokenDelay: Long? = 0
    private var appVersion = "1.2.3"
    private var operatingSystemVersion = "15"
    private var locale = DeviceLocale(null, null, null)
    private var onForeground: (() -> Unit)? = null
    private var onBackground: (() -> Unit)? = null

    init {
        apply(given)
    }

    /** Changes the facts [json] names. */
    fun apply(json: JSONObject?) {
        json ?: return
        if (json.has("inForeground")) inForeground = json.getBoolean("inForeground")
        if (json.has("permission")) permission = PermissionStatus.entries.first { it.name == wireToName(json.getString("permission")) }
        if (json.has("promptAnswer")) promptAnswer = PermissionStatus.entries.first { it.name == wireToName(json.getString("promptAnswer")) }
        if (json.has("token")) token = json.optStringOrNull("token")
        if (json.has("tokenDelay")) tokenDelay = if (json.get("tokenDelay") == "never") null else json.getLong("tokenDelay")
        if (json.has("appVersion")) appVersion = json.getString("appVersion")
        if (json.has("osVersion")) operatingSystemVersion = json.getString("osVersion")
        if (json.has("anchor")) anchor = json.optStringOrNull("anchor")
        json.optJSONObject("locale")?.let {
            locale = DeviceLocale(it.optStringOrNull("language"), it.optStringOrNull("region"), it.optStringOrNull("timezone"))
        }
    }

    /** A new process: the lifecycle isn't started until its first `initialize`. */
    fun newProcess(inForeground: Boolean) {
        this.inForeground = inForeground
        onForeground = null
        onBackground = null
    }

    fun foreground() {
        inForeground = true
        onForeground?.invoke()
    }

    fun background() {
        inForeground = false
        onBackground?.invoke()
    }

    fun facts() = Triple(appVersion, operatingSystemVersion, token)

    override fun permissionStatus() = permission

    override suspend fun pushToken(): String? {
        delay(tokenDelay ?: awaitCancellation())
        return token
    }

    override suspend fun askForPermission(settingsPrompt: SettingsPrompt?): PermissionStatus {
        if (permission == PermissionStatus.NOT_DETERMINED) permission = promptAnswer
        return permission
    }

    override fun appVersion() = appVersion

    override fun operatingSystemVersion() = operatingSystemVersion

    override fun apnsEnvironment(): String? = null

    override fun deviceLocale() = locale

    override fun startLifecycle(onForeground: () -> Unit, onBackground: () -> Unit) {
        this.onForeground = onForeground
        this.onBackground = onBackground
        if (inForeground) onForeground()
    }

    private fun wireToName(wireName: String) = when (wireName) {
        "notDetermined" -> "NOT_DETERMINED"
        else -> wireName.uppercase()
    }
}
