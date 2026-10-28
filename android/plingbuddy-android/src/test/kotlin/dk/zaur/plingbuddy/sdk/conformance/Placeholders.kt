package dk.zaur.plingbuddy.sdk.conformance

import org.json.JSONArray
import org.json.JSONObject
import java.math.BigDecimal

/**
 * The scenarios' `<installation N>` and `<secret N>` placeholders
 * (`spec/conformance/README.md`, *Placeholders*): fixed values in `given`,
 * bound to the first value they're compared with in `when` and `then`.
 */
internal class Placeholders {
    private val values = HashMap<String, String>()

    /** Replaces the placeholders in a `given` string with their fixed values. */
    fun given(text: String): String = PLACEHOLDER.replace(text) { match -> fixed(match.value) }

    /** Replaces the placeholders in [text] with their bound values; an unbound one fails the scenario. */
    fun substitute(text: String): String =
        PLACEHOLDER.replace(text) { match -> values[match.value] ?: throw AssertionError("${match.value} isn't bound") }

    /** Whether [actual] matches [expected], binding a whole-value placeholder that isn't bound yet. */
    fun match(expected: String, actual: String?): Boolean {
        if (actual == null) return false
        if (expected == "<any>") return true
        val whole = PLACEHOLDER.matchEntire(expected)
        if (whole != null) {
            values[expected]?.let { return it == actual }
            val format = if (whole.groupValues[1] == "installation") INSTALLATION_ID else SECRET
            if (!format.matches(actual) || actual in values.values) return false
            values[expected] = actual
            return true
        }
        if (PLACEHOLDER.containsMatchIn(expected)) return substitute(expected) == actual
        return expected == actual
    }

    /** Whether the org.json value [actual] matches [expected]; objects and arrays must match as a whole. */
    fun matches(expected: Any?, actual: Any?): Boolean = when (expected) {
        null, JSONObject.NULL -> actual == null || actual == JSONObject.NULL
        is JSONObject -> actual is JSONObject &&
            expected.keys().asSequence().toSet() == actual.keys().asSequence().toSet() &&
            expected.keys().asSequence().all { matches(expected.get(it), actual.get(it)) }
        is JSONArray -> actual is JSONArray && expected.length() == actual.length() &&
            (0 until expected.length()).all { matches(expected.get(it), actual.get(it)) }
        is String -> actual is String && match(expected, actual)
        is Number -> actual is Number && BigDecimal(expected.toString()).compareTo(BigDecimal(actual.toString())) == 0
        else -> expected == actual
    }

    private fun fixed(name: String): String = values.getOrPut(name) {
        val match = PLACEHOLDER.matchEntire(name)!!
        val number = match.groupValues[2].toInt()
        if (match.groupValues[1] == "installation") "00000000-0000-4000-8000-%012d".format(number) else "S".repeat(40) + "%03d".format(number)
    }

    private companion object {
        val PLACEHOLDER = Regex("<(installation|secret) (\\d+)>")
        val INSTALLATION_ID = Regex("[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")
        val SECRET = Regex("[A-Za-z0-9_-]{43}")
    }
}
