package dk.zaur.plingbuddy.sdk

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.test.assertFailsWith

/**
 * The data rules on the device's own regular expression engine. Android hands
 * patterns to ICU, not to the JVM's `java.util.regex` that the unit tests run
 * on, and ICU refuses or reads some syntax differently: a pattern that passes
 * under Robolectric has crashed on a device before.
 */
@RunWith(AndroidJUnit4::class)
internal class DataRulesDeviceTest {
    @Test
    fun validValuesAreAccepted() {
        for (email in listOf("jane@example.com", "jane.doe+news@sub.example.co.uk", "ünïcode@exämple.dk")) DataRules.email(email)
        for (country in listOf("DK", "dk")) DataRules.country(country)
        for (baseUrl in listOf("https://app.plingbuddy.com/", "http://localhost:8000/", "http://10.0.2.2:8000/", "http://192.168.1.20:8000/")) {
            DataRules.baseUrl(baseUrl)
        }
    }

    @Test
    fun invalidValuesAreRefused() {
        // A space, a no-break space (a Unicode separator ICU's \s already covers), a trailing newline, no dot, no local part.
        for (email in listOf("jane doe@example.com", "jane doe@example.com", "jane@example.com\n", "jane@example", "@example.com")) {
            assertFailsWith<InvalidArgument>(email) { DataRules.email(email) }
        }
        for (country in listOf("D", "DNK", "D1")) assertFailsWith<InvalidArgument>(country) { DataRules.country(country) }
        // Plain http only to the local machine or a private network.
        for (baseUrl in listOf("http://app.plingbuddy.com/", "http://8.8.8.8/", "http://192.168.1.300/")) {
            assertFailsWith<InvalidArgument>(baseUrl) { DataRules.baseUrl(baseUrl) }
        }
    }
}
