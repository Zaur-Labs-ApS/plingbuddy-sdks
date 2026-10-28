import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Firebase needs google-services.json, which is kept out of git. Without it
// the app still builds (as in CI), and the SDK just gets no FCM token.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

android {
    // The Flutter example's id, so the same local google-services.json gives real tokens.
    namespace = "dk.zaur.plingbuddy.example"
    compileSdk = 36

    defaultConfig {
        applicationId = "dk.zaur.notification_backend_example"
        minSdk = 24
        targetSdk = 36
        versionCode = 1
        versionName = "1.0.0"
        // Pass -PbackendUrl=... and -PapplicationId=... to point the example elsewhere.
        buildConfigField("String", "BACKEND_URL", "\"${project.findProperty("backendUrl") ?: "http://10.0.2.2:8000/"}\"")
        buildConfigField("String", "PLINGBUDDY_APPLICATION_ID", "\"${project.findProperty("applicationId") ?: "00000000-0000-0000-0000-000000000000"}\"")
    }

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(project(":plingbuddy-android"))
}
