import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("com.google.gms.google-services")
}
// Release signing (git-ignored android/keystore.properties + fitmesh-release.jks; backed up by
// scripts/backup_secrets.sh). Also used as the Play app signing key, so Play builds and sideloaded
// release builds are interchangeable.
val keystoreProps = Properties().apply {
    val f = rootProject.file("keystore.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

// versionCode rises with every commit so a newer APK always installs over an older one in place.
val gitCommitCount: Int = try {
    ProcessBuilder("git", "rev-list", "--count", "HEAD").directory(rootDir).start()
        .inputStream.bufferedReader().readText().trim().toInt()
} catch (e: Exception) { 1 }

android {
    namespace = "org.fitmesh.app"
    compileSdk = 36
    defaultConfig {
        applicationId = "org.fitmesh.app"
        minSdk = 28
        targetSdk = 35
        versionCode = gitCommitCount
        versionName = "0.2.$gitCommitCount"
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { buildConfig = true }
    signingConfigs {
        if (keystoreProps.getProperty("storeFile") != null) create("release") {
            storeFile = rootProject.file(keystoreProps.getProperty("storeFile"))
            storePassword = keystoreProps.getProperty("storePassword")
            keyAlias = keystoreProps.getProperty("keyAlias")
            keyPassword = keystoreProps.getProperty("keyPassword")
        }
    }
    buildTypes {
        // Synthetic-data developer tools are opt-in: ./gradlew -Pfitmesh.devtools=true (scripts: FITMESH_DEVTOOLS=1).
        // Default debug builds are participant-safe: no developer card, no Health Connect WRITE permissions.
        val devTools = (project.findProperty("fitmesh.devtools") as String?) == "true"
        // Release channel: "play" (store updates it; no self-updater, per Play policy) or "direct"
        // (sideloaded release that updates itself until Play takes over). Same signing key for both.
        val channel = (project.findProperty("fitmesh.channel") as String?) ?: "play"
        getByName("debug") {
            buildConfigField("boolean", "DEV_TOOLS", devTools.toString())
            buildConfigField("boolean", "SELF_UPDATE", "true") // sideloaded builds update themselves
        }
        getByName("release") {
            buildConfigField("boolean", "DEV_TOOLS", "false")
            buildConfigField("boolean", "SELF_UPDATE", (channel == "direct").toString())
            signingConfigs.findByName("release")?.let { signingConfig = it }
        }
        if (devTools) sourceSets.getByName("debug").manifest.srcFile("src/devtools/AndroidManifest.xml")
        if (channel == "play") sourceSets.getByName("release").manifest.srcFile("src/play/AndroidManifest.xml")
    }
}
dependencies {
    implementation("androidx.activity:activity-ktx:1.10.1")
    // A transitive dependency pulls an old Fragment; ActivityResult APIs need >= 1.3 (release lint check).
    implementation("androidx.fragment:fragment-ktx:1.8.5")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.health.connect:connect-client:1.1.0")
    implementation("androidx.work:work-runtime-ktx:2.10.0")
    implementation(platform("com.google.firebase:firebase-bom:33.10.0"))
    implementation("com.google.firebase:firebase-auth")
    implementation("com.google.firebase:firebase-firestore")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.9.0")
}
