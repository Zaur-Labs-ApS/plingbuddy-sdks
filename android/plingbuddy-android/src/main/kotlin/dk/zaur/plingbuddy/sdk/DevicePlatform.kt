package dk.zaur.plingbuddy.sdk

/**
 * The device's language, region and time zone. A value the device can't
 * detect is null.
 */
internal data class DeviceLocale(val language: String?, val region: String?, val timezone: String?)

/**
 * What the brain asks of the platform: the facts it sends, the push token and
 * the permission. The Android implementation is the platform glue; tests and
 * the conformance runner pass fakes.
 */
internal interface DevicePlatform {
    /** The backend's `provider`: `firebase` on Android. */
    val provider: String

    /** The backend's `operating_system`: `android`. */
    val operatingSystem: String

    fun permissionStatus(): PermissionStatus

    /** The push token; may take a while. The brain gives up after 15 s. Called only while notifications are allowed. */
    suspend fun pushToken(): String?

    /** Prompts if the system still can, or offers the system Settings; answers the permission afterwards. */
    suspend fun askForPermission(settingsPrompt: SettingsPrompt?): PermissionStatus

    fun appVersion(): String

    fun operatingSystemVersion(): String

    /** The APNs environment, `sandbox` or `production`; null on Android, which sends none. */
    fun apnsEnvironment(): String?

    fun deviceLocale(): DeviceLocale

    /**
     * Starts telling the brain when the app comes to the foreground or goes
     * to the background. Called once, at the first `initialize`; a foreground
     * that's already going on is reported right away.
     */
    fun startLifecycle(onForeground: () -> Unit, onBackground: () -> Unit)
}
