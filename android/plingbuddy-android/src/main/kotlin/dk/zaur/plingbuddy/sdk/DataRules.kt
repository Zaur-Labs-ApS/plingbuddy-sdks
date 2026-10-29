package dk.zaur.plingbuddy.sdk

import org.json.JSONException
import org.json.JSONObject
import java.net.URI
import java.net.URISyntaxException

/**
 * The checks the app's data gets when it's passed in (`spec/api.md`, *Data
 * rules*). Each throws [InvalidArgument] naming the field, so nothing of a
 * call that breaks a rule is stored. Lengths are counted in code points, as
 * the backend counts them.
 */
internal object DataRules {
    private const val MAX_EXTERNAL_ID_LENGTH = 255
    private const val MAX_EMAIL_LENGTH = 254
    private const val MAX_TAG_KEY_LENGTH = 64
    private const val MAX_TAG_VALUE_LENGTH = 255
    const val MAX_TAGS = 100

    // Tag numbers past 15 digits before the point can't be compared as numbers on the backend.
    private const val TAG_NUMBER_LIMIT = 1e15

    // \p{Z} adds the Unicode separators, such as the no-break space, that the JVM's \s leaves out, as
    // NSRegularExpression's \s has them. Not the (?U) flag: Android's ICU regex engine refuses it.
    private val EMAIL = Regex("""[^\s\p{Z}@]+@[^\s\p{Z}@]+\.[^\s\p{Z}@]+""")
    private val COUNTRY = Regex("[A-Za-z]{2}")
    private val IPV4 = Regex("""(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})""")

    fun applicationId(applicationId: String): String {
        if (applicationId.isBlank()) throw InvalidArgument("applicationId", "The application id is blank")
        return applicationId
    }

    /**
     * Returns [baseUrl] with a trailing slash, so endpoints resolved relative
     * to it keep a path prefix. Only `https`, or `http` for a local
     * development backend: the installation secret and identity tokens go
     * with every request and must never cross the internet in cleartext.
     */
    fun baseUrl(baseUrl: String): String {
        val uri = try {
            URI(baseUrl)
        } catch (error: URISyntaxException) {
            throw InvalidArgument("baseUrl", "The base URL isn't a URL")
        }
        val host = uri.host
        val scheme = uri.scheme?.lowercase()
        if (host.isNullOrEmpty() || uri.query != null || uri.fragment != null) {
            throw InvalidArgument("baseUrl", "The base URL must be an absolute URL with a host, without a query")
        }
        if (scheme != "https" && !(scheme == "http" && isLocalDevelopmentHost(host))) {
            throw InvalidArgument("baseUrl", "The base URL must use https; http is only allowed for a local development backend")
        }
        return if (baseUrl.endsWith("/")) baseUrl else "$baseUrl/"
    }

    fun externalId(externalId: String): String {
        val length = codePointLength(externalId)
        if (length < 1 || length > MAX_EXTERNAL_ID_LENGTH) {
            throw InvalidArgument("externalId", "The external id must be 1 to $MAX_EXTERNAL_ID_LENGTH characters")
        }
        if (externalId.contains('\u0000')) throw InvalidArgument("externalId", "The external id contains a NUL character")
        if (externalId.trim() != externalId) {
            throw InvalidArgument("externalId", "The external id starts or ends with whitespace, which the service would trim")
        }
        return externalId
    }

    /** An identity token goes in a header, so it must be printable ASCII without spaces. */
    fun identityToken(token: String): String {
        if (token.isEmpty() || token.any { it < '!' || it > '~' }) {
            throw InvalidArgument("identityToken", "The identity token must be printable ASCII without spaces")
        }
        return token
    }

    fun email(email: String): String {
        if (email.isEmpty()) return email
        if (codePointLength(email) > MAX_EMAIL_LENGTH || !EMAIL.matches(email)) {
            throw InvalidArgument("email", "The email address isn't valid")
        }
        return email
    }

    /** Returns [country] upper-cased, the only form the backend takes. */
    fun country(country: String): String {
        if (country.isEmpty()) return country
        if (!COUNTRY.matches(country)) throw InvalidArgument("country", "The country must be a two-letter ISO 3166-1 code")
        return country.uppercase()
    }

    fun text(field: String, value: String): String {
        if (value.contains('\u0000')) throw InvalidArgument(field, "The $field contains a NUL character")
        return value
    }

    /** Returns [value] as a JSON object with no NUL, NaN or infinity at any depth. */
    fun jsonObject(field: String, value: Map<String, Any?>): JSONObject {
        val json = try {
            toJson(value) as JSONObject
        } catch (error: JSONException) {
            throw InvalidArgument(field, "The $field aren't JSON: ${error.message}")
        }
        if (containsNul(json)) throw InvalidArgument(field, "The $field contain a NUL character")
        return json
    }

    /** Returns the tags' values in their JSON form, after checking each key and value. */
    fun tags(tags: Map<String, Any?>): Map<String, Any> = tags.mapValues { (key, value) ->
        val keyLength = codePointLength(key)
        if (keyLength < 1 || keyLength > MAX_TAG_KEY_LENGTH || key.contains('\u0000')) {
            throw InvalidArgument("tags", "A tag key must be 1 to $MAX_TAG_KEY_LENGTH characters, without NUL")
        }
        when (value) {
            is String -> {
                if (codePointLength(value) > MAX_TAG_VALUE_LENGTH || value.contains('\u0000')) {
                    throw InvalidArgument("tags", "The value of tag '$key' must be at most $MAX_TAG_VALUE_LENGTH characters, without NUL")
                }
                value
            }
            is Boolean -> value
            is Number -> {
                val number = value.toDouble()
                if (!number.isFinite() || kotlin.math.abs(number) >= TAG_NUMBER_LIMIT) {
                    throw InvalidArgument("tags", "The value of tag '$key' is too long a number; send it as text")
                }
                value
            }
            else -> throw InvalidArgument("tags", "The value of tag '$key' must be text, a number or true/false")
        }
    }

    /** Checks tag keys for `removeTags`, by the same rules as [tags]. */
    fun tagKeys(keys: Collection<String>): List<String> = tags(keys.associateWith { "" }).keys.toList()

    private fun isLocalDevelopmentHost(host: String): Boolean {
        val bare = host.removePrefix("[").removeSuffix("]").lowercase()
        if (bare == "localhost" || bare == "::1") return true
        val octets = IPV4.matchEntire(bare)?.groupValues?.drop(1)?.map { it.toInt() } ?: return false
        if (octets.any { it > 255 }) return false
        val (first, second) = octets
        return first == 127 || first == 10 || (first == 172 && second in 16..31) || (first == 192 && second == 168)
    }
}
