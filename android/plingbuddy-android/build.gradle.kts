import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
    id("com.vanniktech.maven.publish")
}

// Composite builds substitute dependencies by group and project name, so the
// Flutter example's dependency on com.plingbuddy:plingbuddy-android resolves to this module.
group = "com.plingbuddy"
version = "1.1.0"

// The conformance scenarios both native SDKs run; a changed scenario reruns the tests.
val conformanceDirectory: File = rootProject.file("../spec/conformance")

android {
    namespace = "dk.zaur.plingbuddy.sdk"
    compileSdk = 36

    defaultConfig {
        minSdk = 24
        // The device tests in src/androidTest: what Robolectric can't show, run with connectedDebugAndroidTest.
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        unitTests {
            isIncludeAndroidResources = true
            all {
                it.useJUnitPlatform()
                it.systemProperty("plingbuddy.conformance.dir", conformanceDirectory.absolutePath)
                it.inputs.dir(conformanceDirectory)
                it.testLogging {
                    events("skipped", "failed")
                    exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
                }
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.16.0")
    // `api`: PlingBuddyMessaging.handleMessage takes Firebase's RemoteMessage.
    api("com.google.firebase:firebase-messaging:25.0.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("androidx.lifecycle:lifecycle-process:2.8.7")

    testImplementation("org.jetbrains.kotlin:kotlin-test")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.10.2")
    // Robolectric runs on JUnit 4, so the vintage engine lets it run on the JUnit Platform.
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.16")
    testRuntimeOnly("org.junit.vintage:junit-vintage-engine:5.13.4")

    androidTestImplementation("org.jetbrains.kotlin:kotlin-test")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:rules:1.6.1")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
}

// Published to Maven Central by .github/workflows/release.yml with
// publishAndReleaseToMavenCentral. publishToMavenCentral only uploads, leaving
// the release to the Central Portal, since a release can't be taken back. The
// credentials and the signing key come from ORG_GRADLE_PROJECT_* variables.
mavenPublishing {
    publishToMavenCentral()
    signAllPublications()
    coordinates(group.toString(), "plingbuddy-android", version.toString())

    pom {
        name.set("PlingBuddy Android SDK")
        description.set("Registers an Android app's devices with PlingBuddy, the hosted notification service, keeps them in sync, shows its notifications and reports notification events.")
        url.set("https://docs.plingbuddy.com/")
        licenses {
            license {
                name.set("MIT License")
                url.set("https://opensource.org/licenses/MIT")
                distribution.set("repo")
            }
        }
        developers {
            developer {
                id.set("zaur-labs")
                name.set("Zaur Labs ApS")
                url.set("https://github.com/Zaur-Labs-ApS")
            }
        }
        scm {
            url.set("https://github.com/Zaur-Labs-ApS/plingbuddy-sdks")
            connection.set("scm:git:https://github.com/Zaur-Labs-ApS/plingbuddy-sdks.git")
            developerConnection.set("scm:git:ssh://git@github.com/Zaur-Labs-ApS/plingbuddy-sdks.git")
        }
    }
}
