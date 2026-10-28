package dk.zaur.plingbuddy.sdk

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * Converts a value an app passed in (maps with string keys, lists, strings,
 * numbers, bools and null, nested in any way) into its org.json form.
 *
 * @throws JSONException for a value JSON can't hold, such as NaN, infinity, a
 *   non-string key or an object of another type.
 */
internal fun toJson(value: Any?): Any = when (value) {
    null, JSONObject.NULL -> JSONObject.NULL
    is JSONObject, is JSONArray, is String, is Boolean -> value
    is Map<*, *> -> JSONObject().also { json ->
        for ((key, item) in value) {
            if (key !is String) throw JSONException("Keys must be strings")
            json.put(key, toJson(item))
        }
    }
    is Collection<*> -> JSONArray().also { array -> value.forEach { array.put(toJson(it)) } }
    is Array<*> -> toJson(value.toList())
    is Double, is Float -> if ((value as Number).toDouble().isFinite()) value else throw JSONException("Not a finite number")
    is Number -> value
    else -> throw JSONException("Not a JSON value: ${value.javaClass.simpleName}")
}

/** Converts an org.json value back into plain Kotlin maps, lists and scalars, with null for JSON null. */
internal fun fromJson(value: Any?): Any? = when (value) {
    null, JSONObject.NULL -> null
    is JSONObject -> value.keys().asSequence().associateWith { fromJson(value.opt(it)) }
    is JSONArray -> (0 until value.length()).map { fromJson(value.opt(it)) }
    else -> value
}

/** Whether a NUL character appears in any key or string of [value], at any depth. */
internal fun containsNul(value: Any?): Boolean = when (value) {
    is String -> value.contains('\u0000')
    is JSONObject -> value.keys().asSequence().any { it.contains('\u0000') || containsNul(value.opt(it)) }
    is JSONArray -> (0 until value.length()).any { containsNul(value.opt(it)) }
    else -> false
}

/** Whether two org.json values encode to the same JSON. */
internal fun jsonEquals(first: Any?, second: Any?): Boolean = jsonText(first) == jsonText(second)

/** The JSON text of an org.json value, scalars included. */
internal fun jsonText(value: Any?): String = JSONArray().put(value ?: JSONObject.NULL).toString()

/** A deep copy of [json]. */
internal fun JSONObject.deepCopy(): JSONObject = JSONObject(toString())

/** The length of [text] in Unicode code points, as the backend counts it. */
internal fun codePointLength(text: String): Int = text.codePointCount(0, text.length)

/** [text] cut to at most [maxCodePoints] code points, never splitting a surrogate pair. */
internal fun cutToCodePoints(text: String, maxCodePoints: Int): String =
    if (codePointLength(text) <= maxCodePoints) text else text.substring(0, text.offsetByCodePoints(0, maxCodePoints))

/** The string at [key], or null when it's missing or JSON null. */
internal fun JSONObject.optStringOrNull(key: String): String? = if (isNull(key)) null else optString(key)
