import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinVersion

plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("com.vanniktech.maven.publish")
}

android {
    namespace = "com.devndin.muslimads"
    compileSdk = 36

    defaultConfig {
        minSdk = 23
    }

    buildFeatures {
        compose = true
        buildConfig = false
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    testOptions {
        // Android stubs return defaults instead of throwing in JVM tests (org.json comes from the test classpath).
        unitTests.isReturnDefaultValues = true
    }
}

kotlin {
    explicitApi()
    // Readable by apps on Kotlin 2.0 and up, and no newer stdlib forced on them.
    coreLibrariesVersion = "2.1.21"
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_11)
        languageVersion.set(KotlinVersion.KOTLIN_2_1)
        apiVersion.set(KotlinVersion.KOTLIN_2_1)
    }
}

// Deliberately old minimums: a library forces its versions up on every app that uses it
// (Compose 1.8 / lifecycle 2.8 still build with AGP 8 and compileSdk 35). Apps resolve newer ones.
dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.05.01"))
    api("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")

    testImplementation("junit:junit:4.13.2")
    // The real org.json: android.jar only ships stubs.
    testImplementation("org.json:json:20250517")
}

mavenPublishing {
    publishToMavenCentral()
    // Signing keys live outside the repo; without them (local builds) nothing is signed.
    if (providers.gradleProperty("signingInMemoryKey").isPresent ||
        providers.gradleProperty("signing.keyId").isPresent
    ) {
        signAllPublications()
    }

    coordinates("com.devndin", "muslim-ads", "1.0.0")

    pom {
        name.set("Muslim Ads")
        description.set("Official Android library of Muslim Ads, the ad network for Muslim apps and sites: one Jetpack Compose component per ad slot.")
        inceptionYear.set("2026")
        url.set("https://github.com/karim-bouchez/muslim-ads-sdk")
        licenses {
            license {
                name.set("MIT License")
                url.set("https://opensource.org/licenses/MIT")
                distribution.set("repo")
            }
        }
        developers {
            developer {
                id.set("devndin")
                name.set("dev&din")
                url.set("https://devndin.com")
            }
        }
        scm {
            url.set("https://github.com/karim-bouchez/muslim-ads-sdk")
            connection.set("scm:git:git://github.com/karim-bouchez/muslim-ads-sdk.git")
            developerConnection.set("scm:git:ssh://git@github.com/karim-bouchez/muslim-ads-sdk.git")
        }
    }
}
