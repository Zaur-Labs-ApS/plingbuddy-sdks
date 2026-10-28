package dk.zaur.plingbuddy.example

import android.app.Application
import android.util.Log
import dk.zaur.plingbuddy.sdk.Configuration
import dk.zaur.plingbuddy.sdk.PlingBuddy

/** Starts the SDK when the app's process starts, as apps should. */
class ExampleApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        PlingBuddy.setErrorListener { error -> Log.i("plingbuddy example", "${error.code}: ${error.message}") }
        PlingBuddy.initialize(
            this,
            Configuration(
                applicationId = BuildConfig.PLINGBUDDY_APPLICATION_ID,
                baseUrl = BuildConfig.BACKEND_URL,
                fetchLocaleAndTimezone = true,
            ),
        )
    }
}
