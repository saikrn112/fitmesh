plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("com.google.gms.google-services")
}
android {
    namespace = "org.fitmesh.app"
    compileSdk = 36
    defaultConfig {
        applicationId = "org.fitmesh.app"
        minSdk = 28
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { buildConfig = true }
    buildTypes {
        // Synthetic-data developer tools are opt-in: ./gradlew -Pfitmesh.devtools=true (scripts: FITMESH_DEVTOOLS=1).
        // Default debug builds are participant-safe: no developer card, no Health Connect WRITE permissions.
        val devTools = (project.findProperty("fitmesh.devtools") as String?) == "true"
        getByName("debug") { buildConfigField("boolean", "DEV_TOOLS", devTools.toString()) }
        getByName("release") { buildConfigField("boolean", "DEV_TOOLS", "false") }
        if (devTools) sourceSets.getByName("debug").manifest.srcFile("src/devtools/AndroidManifest.xml")
    }
}
dependencies {
    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.health.connect:connect-client:1.1.0")
    implementation("androidx.work:work-runtime-ktx:2.10.0")
    implementation(platform("com.google.firebase:firebase-bom:33.10.0"))
    implementation("com.google.firebase:firebase-auth")
    implementation("com.google.firebase:firebase-firestore")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.9.0")
}
