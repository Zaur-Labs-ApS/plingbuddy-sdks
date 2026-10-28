import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

// Composite builds substitute dependencies by group and project name, so the
// Flutter example's dependency on dk.zaur:plingbuddy-android resolves to this module.
group = "dk.zaur"
version = "0.1.0"

// Mockito can't attach its inline mock maker itself on newer JDKs without a
// warning (and won't at all in a future JDK), so it's loaded as an agent.
val mockitoAgent: Configuration = configurations.create("mockitoAgent")

android {
    namespace = "dk.zaur.plingbuddy.sdk"
    compileSdk = 36

    defaultConfig {
        minSdk = 24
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
                it.jvmArgs("-javaagent:${mockitoAgent.asPath}")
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
    implementation("com.google.firebase:firebase-messaging:25.0.1")

    testImplementation("org.jetbrains.kotlin:kotlin-test")
    testImplementation("org.mockito:mockito-core:5.20.0")
    mockitoAgent("org.mockito:mockito-core:5.20.0") { isTransitive = false }
    // Robolectric runs on JUnit 4, so the vintage engine lets it run on the JUnit Platform.
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.16")
    testRuntimeOnly("org.junit.vintage:junit-vintage-engine:5.13.4")
}
