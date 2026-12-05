package dk.zaur.plingbuddy.sdk

import org.json.JSONException
import org.json.JSONObject

/**
 * One value of the desired record with its dirty mark: 0 when the backend has
 * it, otherwise the counter value it was last marked with. Marks are counters,
 * not value comparisons, so marking a key again while a `PUT` is in flight
 * survives that `PUT`'s answer even when the value didn't change.
 *
 * @property value The value in its org.json form; [JSONObject.NULL] for a removed tag.
 */
internal class RecordEntry(var value: Any, var mark: Long)

/**
 * What the app set for the current user: the recipient fields, metadata keys
 * and tags, each with a dirty mark (`docs/internal/design/native-brain.md` 4.2).
 */
internal class Record {
    /** `email`, `country`, `language`, `timezone` and `notification_preference`; an empty string clears one of the first four on the backend. */
    val fields = LinkedHashMap<String, RecordEntry>()
    val metadata = LinkedHashMap<String, RecordEntry>()
    val tags = LinkedHashMap<String, RecordEntry>()

    /** Every entry, keyed like `fields.email`, `metadata.plan` or `tags.beta`. */
    fun entries(): Sequence<Pair<String, RecordEntry>> =
        fields.asSequence().map { "$FIELDS.${it.key}" to it.value } +
            metadata.asSequence().map { "$METADATA.${it.key}" to it.value } +
            tags.asSequence().map { "$TAGS.${it.key}" to it.value }

    val isDirty: Boolean get() = entries().any { it.second.mark != 0L }

    /** How many tags have a value, which the backend allows at most [DataRules.MAX_TAGS] of. */
    val tagCount: Int get() = tags.values.count { it.value != JSONObject.NULL }

    fun clear() {
        fields.clear()
        metadata.clear()
        tags.clear()
    }

    /** Clears the marks that still have the value they had in [carried], and forgets removed tags once the backend has them. */
    fun accept(carried: Map<String, Long>) {
        for ((key, entry) in entries()) {
            if (carried[key] == entry.mark) entry.mark = 0
        }
        tags.entries.removeAll { it.value.value == JSONObject.NULL && it.value.mark == 0L }
    }

    companion object {
        const val FIELDS = "fields"
        const val METADATA = "metadata"
        const val TAGS = "tags"
        const val EMAIL = "email"
        const val COUNTRY = "country"
        const val LANGUAGE = "language"
        const val TIMEZONE = "timezone"
        const val NOTIFICATION_PREFERENCE = "notification_preference"

        /** The fields the device's locale can fill in, in the order they're sent. */
        val LOCALE_FIELDS = listOf(COUNTRY, LANGUAGE, TIMEZONE)

        /** The fields only the app sets, sent as stored when dirty. */
        val APP_FIELDS = listOf(EMAIL, NOTIFICATION_PREFERENCE)

        /** A recipient field's name in the public API, which errors report; the backend's name for the others. */
        fun apiName(field: String): String = if (field == NOTIFICATION_PREFERENCE) "notificationPreference" else field
    }
}

/**
 * What the backend accepted with the installation's last accepted `PUT`, to
 * tell whether anything has to be sent.
 *
 * @property deviceProperties The device properties as JSON text.
 * @property locale The device locale values that `PUT` carried, by field.
 */
internal data class AcceptedValues(
    val externalId: String?,
    val providerToken: String?,
    val appVersion: String,
    val operatingSystemVersion: String,
    val environment: String?,
    val deviceProperties: String,
    val locale: Map<String, String>,
)

/**
 * A deletion of the recipient the app asked for, waiting to be sent
 * (`spec/api.md`, *Deleting the recipient*).
 *
 * @property externalId The user it deletes, or null for an anonymous one.
 */
internal data class PendingDeletion(val externalId: String?)

/**
 * Everything the brain persists (`docs/internal/design/native-brain.md` 4.1): the scope,
 * the installation, the configuration, the desired state and what the backend
 * accepted. Only touched under [StateStore]'s lock.
 */
internal class State(
    var applicationId: String,
    var baseUrl: String,
    var installationId: String,
    var installationSecret: String,
    var anchor: String,
) {
    var revision: Long = 0
    var showNotificationsInForeground: Boolean? = null
    var fetchLocaleAndTimezone: Boolean = false

    /** The app's user, or null when anonymous. */
    var externalId: String? = null
    val record = Record()
    var deviceProperties = JSONObject()

    /** The last accepted values, or null while the installation was never accepted. */
    var accepted: AcceptedValues? = null

    /** The last non-null push token the backend accepted. */
    var lastAcceptedToken: String? = null

    /** The last permission status read, by its wire name. */
    var lastPermission: String? = null

    /** The last dirty mark handed out. */
    var nextMark: Long = 0

    /** The deletion of the recipient waiting to be sent, or null. */
    var deletion: PendingDeletion? = null

    /** After a deletion: the new installation isn't sent until the next foreground or a change. */
    var awaitingForeground: Boolean = false

    /**
     * A `PUT` went out and no 2xx answered it yet, so the backend may hold the
     * device elsewhere than [accepted] says (`spec/api.md`, *Unconfirmed*).
     */
    var putUnconfirmed: Boolean = false

    val isAccepted: Boolean get() = accepted != null

    /** Whether the app gave the state something to send: a user, a change to the record or device properties. */
    val hasAppData: Boolean get() = externalId != null || record.isDirty || deviceProperties.length() > 0

    fun newMark(): Long = ++nextMark

    /**
     * Gives the device a new installation that the backend never accepted,
     * keeping the desired state but marking the whole record dirty, since the
     * backend's recipient may not have it.
     */
    fun startNewInstallation() {
        installationId = Credentials.newInstallationId()
        installationSecret = Credentials.newInstallationSecret()
        revision = 0
        accepted = null
        putUnconfirmed = false
        // The new installation's first reading is reported, like a device's first.
        lastPermission = null
        markWholeRecordDirty()
    }

    /**
     * The backend deleted the recipient: forgets everything held for the
     * user. A new installation that waits for the next foreground, no
     * accepted values, anonymous, an empty record and no device properties.
     */
    fun forgetDeletedUser() {
        installationId = Credentials.newInstallationId()
        installationSecret = Credentials.newInstallationSecret()
        revision = 0
        accepted = null
        putUnconfirmed = false
        lastAcceptedToken = null
        lastPermission = null
        externalId = null
        record.clear()
        deviceProperties = JSONObject()
        deletion = null
        awaitingForeground = true
    }

    fun markWholeRecordDirty() {
        val mark = newMark()
        record.entries().forEach { it.second.mark = mark }
    }

    /**
     * The app's user becomes [newExternalId] (non-null), as for `login`: from
     * anonymous the whole record is marked dirty, because the device may move
     * to a recipient that lacks it, except the notification preference, which
     * is dropped so an existing user keeps theirs; from another user the
     * record is cleared, because it belonged to that user.
     */
    fun logIn(newExternalId: String) {
        val previous = externalId
        if (previous == newExternalId) return
        externalId = newExternalId
        if (previous == null) {
            // An existing user keeps the preference the backend has for them, not the anonymous device's.
            record.fields.remove(Record.NOTIFICATION_PREFERENCE)
            markWholeRecordDirty()
        } else {
            record.clear()
        }
    }

    /** No user any more. Returns false when the device was anonymous already, which changes nothing. */
    fun logOut(): Boolean {
        if (externalId == null) return false
        externalId = null
        record.clear()
        return true
    }

    /**
     * Sets the recipient fields of [data] that aren't null. With
     * [onlyChanged], as for `initialize`, a field whose value equals the
     * record's isn't marked, so data passed at every launch is sent once.
     */
    fun setRecipientData(data: ValidRecipientData, onlyChanged: Boolean) {
        val mark = newMark()
        for ((field, value) in data.fields) setEntry(record.fields, field, value, mark, onlyChanged)
        data.metadata?.let { metadata ->
            for (key in metadata.keys()) setEntry(record.metadata, key, metadata.get(key), mark, onlyChanged)
        }
    }

    /**
     * Sets [tags], always marking them, or throws [InvalidArgument] if the
     * record would hold more than [DataRules.MAX_TAGS] tags with a value.
     */
    fun setTags(tags: Map<String, Any>) {
        val newKeys = tags.keys.count { key -> record.tags[key]?.value.let { it == null || it == JSONObject.NULL } }
        if (record.tagCount + newKeys > DataRules.MAX_TAGS) {
            throw InvalidArgument("tags", "A recipient can have at most ${DataRules.MAX_TAGS} tags")
        }
        val mark = newMark()
        for ((key, value) in tags) record.tags[key] = RecordEntry(value, mark)
    }

    fun removeTags(keys: Collection<String>) {
        val mark = newMark()
        for (key in keys) record.tags[key] = RecordEntry(JSONObject.NULL, mark)
    }

    private fun setEntry(entries: MutableMap<String, RecordEntry>, key: String, value: Any, mark: Long, onlyChanged: Boolean) {
        val existing = entries[key]
        if (onlyChanged && existing != null && jsonEquals(existing.value, value)) return
        entries[key] = RecordEntry(value, mark)
    }
}

/**
 * Recipient data after the data rules: [fields] holds the set scalar fields
 * (country upper-cased), [metadata] the metadata keys.
 */
internal class ValidRecipientData(val fields: Map<String, String>, val metadata: JSONObject?) {
    companion object {
        /** Checks [data] against the data rules, or throws [InvalidArgument]. */
        fun from(data: RecipientData): ValidRecipientData {
            val fields = LinkedHashMap<String, String>()
            data.email?.let { fields[Record.EMAIL] = DataRules.email(it) }
            data.country?.let { fields[Record.COUNTRY] = DataRules.country(it) }
            data.language?.let { fields[Record.LANGUAGE] = DataRules.text(Record.LANGUAGE, it) }
            data.timezone?.let { fields[Record.TIMEZONE] = DataRules.text(Record.TIMEZONE, it) }
            data.notificationPreference?.let { fields[Record.NOTIFICATION_PREFERENCE] = it.wireName }
            val metadata = data.metadata?.let { DataRules.jsonObject("metadata", it) }
            return ValidRecipientData(fields, metadata)
        }
    }
}

/** Turns a [State] into the state file's JSON and back. */
internal object StateCodec {
    const val VERSION = 1

    fun encode(state: State): JSONObject = JSONObject()
        .put("version", VERSION)
        .put("applicationId", state.applicationId)
        .put("baseUrl", state.baseUrl)
        .put("installationId", state.installationId)
        .put("installationSecret", state.installationSecret)
        .put("anchor", state.anchor)
        .put("revision", state.revision)
        .put("showNotificationsInForeground", state.showNotificationsInForeground ?: JSONObject.NULL)
        .put("fetchLocaleAndTimezone", state.fetchLocaleAndTimezone)
        .put("externalId", state.externalId ?: JSONObject.NULL)
        .put(
            "record",
            JSONObject()
                .put(Record.FIELDS, encodeEntries(state.record.fields))
                .put(Record.METADATA, encodeEntries(state.record.metadata))
                .put(Record.TAGS, encodeEntries(state.record.tags)),
        )
        .put("deviceProperties", state.deviceProperties)
        .put("accepted", state.accepted?.let(::encodeAccepted) ?: JSONObject.NULL)
        .put("lastAcceptedToken", state.lastAcceptedToken ?: JSONObject.NULL)
        .put("lastPermission", state.lastPermission ?: JSONObject.NULL)
        .put("nextMark", state.nextMark)
        .put("deletion", state.deletion?.let { JSONObject().put("externalId", it.externalId ?: JSONObject.NULL) } ?: JSONObject.NULL)
        .put("awaitingForeground", state.awaitingForeground)
        .put("putUnconfirmed", state.putUnconfirmed)

    /** Reads a state file's JSON, or throws [JSONException] for one this version can't read. */
    fun decode(json: JSONObject): State {
        if (json.getInt("version") != VERSION) throw JSONException("Unknown state version ${json.get("version")}")
        val state = State(
            applicationId = json.getString("applicationId"),
            baseUrl = json.getString("baseUrl"),
            installationId = json.getString("installationId"),
            installationSecret = json.getString("installationSecret"),
            anchor = json.getString("anchor"),
        )
        state.revision = json.getLong("revision")
        state.showNotificationsInForeground = if (json.isNull("showNotificationsInForeground")) null else json.getBoolean("showNotificationsInForeground")
        state.fetchLocaleAndTimezone = json.getBoolean("fetchLocaleAndTimezone")
        state.externalId = json.optStringOrNull("externalId")
        val record = json.getJSONObject("record")
        decodeEntries(record.getJSONObject(Record.FIELDS), state.record.fields)
        decodeEntries(record.getJSONObject(Record.METADATA), state.record.metadata)
        decodeEntries(record.getJSONObject(Record.TAGS), state.record.tags)
        state.deviceProperties = json.getJSONObject("deviceProperties")
        state.accepted = if (json.isNull("accepted")) null else decodeAccepted(json.getJSONObject("accepted"))
        state.lastAcceptedToken = json.optStringOrNull("lastAcceptedToken")
        state.lastPermission = json.optStringOrNull("lastPermission")
        state.nextMark = json.getLong("nextMark")
        // These are newer than the file format, so a file without them reads as no deletion and a confirmed PUT.
        state.deletion = json.optJSONObject("deletion")?.let { PendingDeletion(it.optStringOrNull("externalId")) }
        state.awaitingForeground = json.optBoolean("awaitingForeground")
        state.putUnconfirmed = json.optBoolean("putUnconfirmed")
        return state
    }

    private fun encodeEntries(entries: Map<String, RecordEntry>): JSONObject = JSONObject().also { json ->
        for ((key, entry) in entries) json.put(key, JSONObject().put("value", entry.value).put("mark", entry.mark))
    }

    private fun decodeEntries(json: JSONObject, into: MutableMap<String, RecordEntry>) {
        for (key in json.keys()) {
            val entry = json.getJSONObject(key)
            into[key] = RecordEntry(entry.get("value"), entry.getLong("mark"))
        }
    }

    private fun encodeAccepted(accepted: AcceptedValues): JSONObject = JSONObject()
        .put("externalId", accepted.externalId ?: JSONObject.NULL)
        .put("providerToken", accepted.providerToken ?: JSONObject.NULL)
        .put("appVersion", accepted.appVersion)
        .put("operatingSystemVersion", accepted.operatingSystemVersion)
        .put("environment", accepted.environment ?: JSONObject.NULL)
        .put("deviceProperties", accepted.deviceProperties)
        .put("locale", JSONObject(accepted.locale))

    private fun decodeAccepted(json: JSONObject): AcceptedValues {
        val locale = json.getJSONObject("locale")
        return AcceptedValues(
            externalId = json.optStringOrNull("externalId"),
            providerToken = json.optStringOrNull("providerToken"),
            appVersion = json.getString("appVersion"),
            operatingSystemVersion = json.getString("operatingSystemVersion"),
            environment = json.optStringOrNull("environment"),
            deviceProperties = json.getString("deviceProperties"),
            locale = locale.keys().asSequence().associateWith { locale.getString(it) },
        )
    }
}
