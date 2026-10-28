package dk.zaur.plingbuddy.sdk

import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

internal class DataRulesTest {
    @Test
    fun theBaseUrlMustBeHttpsExceptForALocalDevelopmentBackend() {
        val allowed = listOf(
            "https://example.com/push" to "https://example.com/push/",
            "https://app.plingbuddy.com/" to "https://app.plingbuddy.com/",
            "http://localhost:8000" to "http://localhost:8000/",
            "http://127.0.0.1:8000/" to "http://127.0.0.1:8000/",
            "http://[::1]:8000" to "http://[::1]:8000/",
            "http://10.0.2.2:8000" to "http://10.0.2.2:8000/",
            "http://192.168.1.20:8000" to "http://192.168.1.20:8000/",
            "http://172.16.0.5" to "http://172.16.0.5/",
        )
        for ((url, normalized) in allowed) assertEquals(normalized, DataRules.baseUrl(url), url)

        val refused = listOf(
            "http://example.com/",
            "http://172.32.0.1/",
            "http://8.8.8.8/",
            "http://192.168.1.300/",
            "ftp://example.com/",
            "example.com",
            "https://example.com/?a=1",
            "not a url",
        )
        for (url in refused) {
            val error = assertFailsWith<InvalidArgument>(url) { DataRules.baseUrl(url) }
            assertEquals("baseUrl", error.field)
        }
    }
}
