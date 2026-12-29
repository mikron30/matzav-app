import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// Explicit opt-in for the Android Auto internal-test candidate only.
val carInternalTest = providers.environmentVariable("MATZAV_CAR_INTERNAL_TEST")
    .orNull == "1"
val configuredAdMobAppId = providers
    .environmentVariable("MATZAV_ADMOB_ANDROID_APP_ID")
    .orNull
val buildingRelease = gradle.startParameter.taskNames.any {
    it.contains("release", ignoreCase = true)
}
if (buildingRelease && configuredAdMobAppId.isNullOrBlank()) {
    throw GradleException(
        "MATZAV_ADMOB_ANDROID_APP_ID is required for release builds. " +
            "Use Google's sample app ID only for an internal test build.",
    )
}

android {
    namespace = "com.mikron30.matzav"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.mikron30.matzav"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName + (if (carInternalTest) "-auto-test" else "")
        manifestPlaceholders["matzavAdMobAppId"] =
            configuredAdMobAppId ?: "ca-app-pub-3940256099942544~3347511713"
    }

    signingConfigs {
        create("release") {
            keyAlias = (if (carInternalTest) System.getenv("CM_KEY_ALIAS") else null)
                ?: keystoreProperties["keyAlias"] as String?
            keyPassword = (if (carInternalTest) System.getenv("CM_KEY_PASSWORD") else null)
                ?: keystoreProperties["keyPassword"] as String?
            storeFile = ((if (carInternalTest) System.getenv("CM_KEYSTORE_PATH") else null)
                ?: keystoreProperties["storeFile"])?.let { file(it) }
            storePassword = (if (carInternalTest) System.getenv("CM_KEYSTORE_PASSWORD") else null)
                ?: keystoreProperties["storePassword"] as String?
        }
    }

    // Include the exact tested debug car code only in explicitly opted-in release builds.
    if (carInternalTest) {
        sourceSets.getByName("release").apply {
            manifest.srcFile("src/debug/AndroidManifest.xml")
            java.srcDirs("src/debug/java", "src/debug/kotlin")
            res.srcDir("src/debug/res")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

dependencies {
    // Car App Library is debug-only unless explicitly building the internal-test candidate.
    debugImplementation("androidx.car.app:app:1.7.0")
    debugImplementation("androidx.car.app:app-projected:1.7.0")
    if (carInternalTest) {
        releaseImplementation("androidx.car.app:app:1.7.0")
        releaseImplementation("androidx.car.app:app-projected:1.7.0")
    }
    implementation("androidx.work:work-runtime:2.10.5")
    // WorkManager Operation.result exposes Guava ListenableFuture to Kotlin.
    implementation("com.google.guava:guava:33.4.8-android")
    implementation("com.google.android.gms:play-services-auth:21.6.0")
    implementation("com.google.android.gms:play-services-location:21.4.0")
    implementation(platform("com.google.firebase:firebase-bom:34.17.0"))
    implementation("com.google.firebase:firebase-auth")
    implementation("com.google.firebase:firebase-firestore")
}

flutter {
    source = "../.."
}
