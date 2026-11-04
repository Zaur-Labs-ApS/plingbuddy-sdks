package dk.zaur.plingbuddy.sdk

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertIs

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
internal class BridgeTest {
    /** Records each operation as text, answering what the tests set. */
    private class FakeTarget : BridgeTarget {
        val calls = mutableListOf<String>()
        var reportError: ((PlingBuddyError) -> Unit)? = null
        var provider: IdentityTokenProvider? = null

        override fun initialize(configuration: Configuration, externalId: String?, recipientData: RecipientData?, deviceProperties: Map<String, Any?>?) {
            provider = configuration.identityTokenProvider
            calls.add("initialize ${configuration.copy(identityTokenProvider = null)} provider=${provider != null} $externalId $recipientData $deviceProperties")
        }

        override fun login(externalId: String, identityToken: String?) { calls.add("login $externalId $identityToken") }
        override fun logout() { calls.add("logout") }
        override fun setRecipientData(recipientData: RecipientData) { calls.add("setRecipientData $recipientData") }
        override fun setNotificationPreference(preference: NotificationPreference) { calls.add("setNotificationPreference $preference") }
        override fun setTags(tags: Map<String, Any?>) { calls.add("setTags $tags") }
        override fun removeTags(keys: List<String>) { calls.add("removeTags $keys") }
        override fun setDeviceProperties(properties: Map<String, Any?>) { calls.add("setDeviceProperties $properties") }

        override fun deleteRecipient(): Deferred<DeletionOutcome> {
            calls.add("deleteRecipient")
            return CompletableDeferred(DeletionOutcome.PENDING)
        }

        override suspend fun askForPermission(settingsPrompt: SettingsPrompt?): Boolean {
            calls.add("askForPermission $settingsPrompt")
            return true
        }

        override fun permissionStatus(): PermissionStatus {
            calls.add("permissionStatus")
            return PermissionStatus.PROVISIONAL
        }

        override suspend fun pushToken(): String? {
            calls.add("pushToken")
            return "push-token"
        }

        override fun setErrorListener(listener: ((PlingBuddyError) -> Unit)?) { reportError = listener }
    }

    private val target = FakeTarget()
    private val events = mutableListOf<Pair<String, String>>()

    private fun TestScope.bridge() = Bridge(target, this)

    /** Runs [command] and answers its result JSON, or `error <code>`. */
    private fun TestScope.handle(bridge: Bridge, command: String, arguments: String): String {
        var answer = "no answer"
        bridge.handle(command, arguments) { result, code, _ -> answer = code?.let { "error $it" } ?: result.toString() }
        runCurrent()
        return answer
    }

    @Test
    fun everyCommandReachesItsOperationWithTheBridgesDefaults() = runTest {
        val bridge = bridge()
        val table = listOf(
            Triple(
                "initialize", """{"applicationId": "app-1"}""",
                "initialize Configuration(applicationId=app-1, baseUrl=https://app.plingbuddy.com/, showNotificationsInForeground=null, fetchLocaleAndTimezone=false, identityTokenProvider=null) provider=false null null null",
            ) to "null",
            Triple(
                "initialize",
                """{"applicationId": "app-1", "baseUrl": "https://staging.plingbuddy.com/", "showNotificationsInForeground": false, "fetchLocaleAndTimezone": true, "hasIdentityTokenProvider": true, "externalId": "user-1", "recipientData": {"email": "a@example.com", "metadata": {"plan": "pro"}}, "deviceProperties": {"model": "Pixel 9"}, "unknown": 1}""",
                "initialize Configuration(applicationId=app-1, baseUrl=https://staging.plingbuddy.com/, showNotificationsInForeground=false, fetchLocaleAndTimezone=true, identityTokenProvider=null) provider=true user-1 RecipientData(email=a@example.com, country=null, language=null, timezone=null, metadata={plan=pro}, notificationPreference=null) {model=Pixel 9}",
            ) to "null",
            Triple("login", """{"externalId": "user-1", "identityToken": "token-a"}""", "login user-1 token-a") to "null",
            Triple("login", """{"externalId": "user-1"}""", "login user-1 null") to "null",
            Triple("logout", "{}", "logout") to "null",
            Triple(
                "setRecipientData", """{"email": "", "country": "dk", "language": null, "notificationPreference": "required"}""",
                "setRecipientData RecipientData(email=, country=dk, language=null, timezone=null, metadata=null, notificationPreference=REQUIRED)",
            ) to "null",
            Triple("setNotificationPreference", """{"preference": "all"}""", "setNotificationPreference ALL") to "null",
            Triple("setTags", """{"tags": {"plan": "pro", "level": 3, "beta": true}}""", "setTags {plan=pro, level=3, beta=true}") to "null",
            Triple("removeTags", """{"keys": ["plan"]}""", "removeTags [plan]") to "null",
            Triple("setDeviceProperties", """{"properties": {"model": "Pixel 9"}}""", "setDeviceProperties {model=Pixel 9}") to "null",
            Triple("askForPermission", "{}", "askForPermission null") to "true",
            Triple(
                "askForPermission", """{"settingsPrompt": {"title": "Notifications"}}""",
                "askForPermission SettingsPrompt(title=Notifications, message=null, openButton=null, cancelButton=null)",
            ) to "true",
            Triple("permissionStatus", "", "permissionStatus") to "\"provisional\"",
            Triple("pushToken", "{}", "pushToken") to "\"push-token\"",
            Triple("deleteRecipient", "{}", "deleteRecipient") to "\"pending\"",
        )
        for ((call, result) in table) {
            val (command, arguments, expectedCall) = call
            target.calls.clear()

            assertEquals(result, handle(bridge, command, arguments), command)
            assertEquals(listOf(expectedCall), target.calls, command)
        }
    }

    @Test
    fun aCommandThatCantBeRunAnswersAnErrorAndRunsNothing() = runTest {
        val bridge = bridge()
        val table = listOf(
            "unknownCommand" to "{}" to "error not_implemented",
            "initialize" to "{}" to "error malformed_arguments",
            "initialize" to """{"applicationId": 1}""" to "error malformed_arguments",
            "login" to "[]" to "error malformed_arguments",
            "setTags" to """{"tags": ["plan"]}""" to "error malformed_arguments",
            "removeTags" to """{"keys": [1]}""" to "error malformed_arguments",
            "setNotificationPreference" to "{}" to "error malformed_arguments",
            "setNotificationPreference" to """{"preference": "promotional"}""" to "error malformed_arguments",
            "setRecipientData" to """{"notificationPreference": "ALL"}""" to "error malformed_arguments",
            "initialize" to """{"applicationId": "app-1", "fetchLocaleAndTimezone": "yes"}""" to "error malformed_arguments",
        )
        for ((call, expected) in table) {
            assertEquals(expected, handle(bridge, call.first, call.second), "${call.first} ${call.second}")
        }
        assertEquals(emptyList(), target.calls)
    }

    @Test
    fun errorsBecomeEventsAndWaitForAListener() = runTest {
        val bridge = bridge()
        repeat(52) { index -> target.reportError!!(PlingBuddyError("unreachable", "error $index", null, transient = true)) }

        bridge.setEventListener { name, payload -> events.add(name to payload) }
        target.reportError!!(PlingBuddyError("invalid_argument", "late", "email"))

        assertEquals(51, events.size)
        assertEquals("error 2", JSONObject(events.first().second).getString("message"), "the oldest two were dropped")
        val last = JSONObject(events.last().second)
        assertEquals("error", events.last().first)
        assertEquals("invalid_argument", last.getString("code"))
        assertEquals("email", last.getString("field"))
        assertEquals(false, last.getBoolean("transient"))
    }

    @Test
    fun anIdentityTokenRequestIsAnsweredByItsReply() = runTest {
        val bridge = bridge()
        handle(bridge, "initialize", """{"applicationId": "app-1", "hasIdentityTokenProvider": true}""")
        val token = async { target.provider!!.identityToken("user-1") }
        runCurrent()

        bridge.setEventListener { name, payload -> events.add(name to payload) }
        val (name, payload) = events.single()
        assertEquals("identityTokenRequested", name, "an open request is delivered when a listener attaches")
        val request = JSONObject(payload)
        assertEquals("user-1", request.getString("externalId"))
        handle(bridge, "provideIdentityToken", """{"requestId": "another-request", "token": "wrong"}""")
        handle(bridge, "provideIdentityToken", """{"requestId": "${request.getString("requestId")}", "token": "token-a"}""")

        assertEquals("token-a", token.await())
    }

    @Test
    fun aReplyTellsATokenNoTokenAndAFailureApart() = runTest {
        val cases = listOf(
            """"token": "token-a"""" to "token-a",
            """"token": null""" to "no token",
            """"failed": true, "token": "ignored"""" to "failed",
        )
        for ((reply, expected) in cases) {
            val bridge = bridge()
            handle(bridge, "initialize", """{"applicationId": "app-1", "hasIdentityTokenProvider": true}""")
            val answer = async { runCatching { target.provider!!.identityToken("user-1") } }
            runCurrent()
            events.clear()
            bridge.setEventListener { name, payload -> events.add(name to payload) }
            val requestId = JSONObject(events.single().second).getString("requestId")

            handle(bridge, "provideIdentityToken", """{"requestId": "$requestId", $reply}""")

            val outcome = answer.await().fold({ it ?: "no token" }, { if (it is IdentityTokenRequestFailed) "failed" else "threw $it" })
            assertEquals(expected, outcome, reply)
        }
    }

    @Test
    fun anUnansweredIdentityTokenRequestFailsAfterTenSeconds() = runTest {
        val bridge = bridge()
        handle(bridge, "initialize", """{"applicationId": "app-1", "hasIdentityTokenProvider": true}""")
        val token = async { runCatching { target.provider!!.identityToken("user-1") } }
        advanceTimeBy(10_001)

        assertIs<IdentityTokenRequestFailed>(token.await().exceptionOrNull(), "so the SDK asks again later")
        bridge.setEventListener { name, payload -> events.add(name to payload) }
        assertEquals(emptyList(), events, "an expired request isn't delivered")
    }
}
