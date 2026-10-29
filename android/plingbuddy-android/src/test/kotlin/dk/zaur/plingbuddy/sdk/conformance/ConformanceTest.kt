package dk.zaur.plingbuddy.sdk.conformance

import org.json.JSONObject
import org.junit.Assume
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.ParameterizedRobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File

/**
 * Runs every scenario in `spec/conformance/` against the Android brain. The
 * iOS SDK runs the same files; a scenario that passes on one and fails on the
 * other is a bug, never a reason to fork it.
 */
@RunWith(ParameterizedRobolectricTestRunner::class)
@Config(sdk = [33])
internal class ConformanceTest(
    private val name: String,
    private val path: String,
    private val index: Int,
) {
    @Test
    fun scenario() {
        val scenarios = JSONObject(File(path).readText()).getJSONArray("scenarios")
        // The names were found by text: another "name" key in a file would shift them.
        check(index < scenarios.length() && scenarios.getJSONObject(index).getString("name") == name) {
            "$name isn't scenario $index of $path; a \"name\" key outside a scenario's own throws the regex off"
        }
        val scenario = scenarios.getJSONObject(index)
        val platforms = scenario.optJSONArray("platforms")
        Assume.assumeTrue(platforms == null || (0 until platforms.length()).any { platforms.getString(it) == "android" })
        ConformanceRun(RuntimeEnvironment.getApplication(), scenario).run()
    }

    companion object {
        // org.json only works inside Robolectric's sandbox, so the names are found by their text.
        private val NAME = Regex("\"name\": \"([^\"]+)\"")

        @JvmStatic
        @ParameterizedRobolectricTestRunner.Parameters(name = "{0}")
        fun scenarios(): List<Array<Any>> {
            val directory = File(System.getProperty("plingbuddy.conformance.dir") ?: error("plingbuddy.conformance.dir isn't set"))
            val files = directory.listFiles { file -> file.name.endsWith(".json") }.orEmpty().sortedBy { it.name }
            check(files.isNotEmpty()) { "No conformance scenarios in $directory" }
            return files.flatMap { file ->
                val names = NAME.findAll(file.readText()).toList()
                // Otherwise a file in another JSON layout would have its scenarios skipped without a failure.
                check(names.isNotEmpty()) { "No scenario names found in $file" }
                names.mapIndexed { index, match -> arrayOf<Any>(match.groupValues[1], file.path, index) }
            }
        }
    }
}
