plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}
android {
    namespace = "nl.kasperwolsink.peers"
    compileSdk = 35
    defaultConfig {
        applicationId = "nl.kasperwolsink.peers"
        minSdk = 26
        targetSdk = 35
        versionCode = providers.gradleProperty("peersBuild").orElse("1").get().toInt()
        versionName = providers.gradleProperty("peersVersion").orElse("0.0.0").get()
        resValue("string", "peers_display_version",
            providers.gradleProperty("peersDisplayVersion").orElse("0.0.0-dev").get())
    }
    if (providers.gradleProperty("peersSignRelease").orNull == "true") {
        val releaseKey = signingConfigs.create("release") {
            storeFile = file(providers.environmentVariable("PEERS_KEYSTORE").get())
            storePassword = providers.environmentVariable("PEERS_STORE_PASSWORD").get()
            keyAlias = providers.environmentVariable("PEERS_KEY_ALIAS").get()
            keyPassword = providers.environmentVariable("PEERS_KEY_PASSWORD").get()
        }
        buildTypes.getByName("release").signingConfig = releaseKey
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    testOptions { unitTests.isIncludeAndroidResources = true }
    buildFeatures { compose = true }
    packaging {
        resources.excludes += "META-INF/versions/9/OSGI-INF/MANIFEST.MF"
    }
}
kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}
dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.14.1")
    testImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-test-manifest")

    constraints {
        implementation("androidx.fragment:fragment:1.3.0") {
            because("The Activity Result API requires Fragment 1.3.0 or newer")
        }
    }
    implementation(platform("androidx.compose:compose-bom:2025.04.01"))
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.1")
    implementation("com.google.android.gms:play-services-nearby:19.5.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.1")
    implementation("org.bouncycastle:bcprov-jdk18on:1.80")
    implementation("com.google.code.gson:gson:2.12.1")
}
