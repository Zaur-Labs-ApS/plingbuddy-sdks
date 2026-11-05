package dk.zaur.plingbuddy.example

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import dk.zaur.plingbuddy.sdk.PlingBuddy

/**
 * Signs a user in and out and asks for notification permission. The SDK never
 * throws, so the screen shows what was asked for; failures are in the log.
 */
class MainActivity : Activity() {
    private lateinit var status: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        status = TextView(this)
        val externalId = EditText(this).apply { hint = "External id" }
        val signIn = Button(this).apply {
            text = "Sign in"
            setOnClickListener {
                PlingBuddy.login(externalId.text.toString())
                showStatus("Signed in as ${externalId.text}")
            }
        }
        val logOut = Button(this).apply {
            text = "Log out"
            setOnClickListener {
                PlingBuddy.logout()
                showStatus("Logged out")
            }
        }
        val deleteRecipient = Button(this).apply {
            text = "Delete recipient"
            setOnClickListener {
                PlingBuddy.deleteRecipient { outcome -> showStatus("Deletion: ${outcome.name.lowercase()}") }
            }
        }
        val askForPermission = Button(this).apply {
            text = "Ask for permission"
            setOnClickListener {
                PlingBuddy.askForPermission(null) { granted -> showStatus("Notifications allowed: $granted") }
            }
        }
        setContentView(
            LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(48, 96, 48, 48)
                listOf(status, externalId, signIn, logOut, deleteRecipient, askForPermission).forEach(::addView)
            },
        )
        showStatus("Anonymous until you sign in")
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // A tap while the app runs arrives here; the SDK reports it opened.
        PlingBuddy.handleIntent(this, intent)
    }

    private fun showStatus(text: String) {
        status.text = "$text\nPermission: ${PlingBuddy.permissionStatus()}"
    }
}
