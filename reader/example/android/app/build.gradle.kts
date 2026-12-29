plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseStore = System.getenv("EXAMPLE_ANDROID_KEYSTORE_PATH")
val releaseStorePassword = System.getenv("EXAMPLE_ANDROID_KEYSTORE_PASSWORD")
val releaseAlias = System.getenv("EXAMPLE_ANDROID_KEY_ALIAS")
val releaseKeyPassword = System.getenv("EXAMPLE_ANDROID_KEY_PASSWORD")
val hasReleaseKey = listOf(releaseStore, releaseStorePassword, releaseAlias, releaseKeyPassword)
    .all { !it.isNullOrBlank() }

gradle.taskGraph.whenReady {
    if (!hasReleaseKey && allTasks.any { it.project == project && it.name.contains("Release") }) {
        throw GradleException(
            "Set EXAMPLE_ANDROID_KEYSTORE_PATH, EXAMPLE_ANDROID_KEYSTORE_PASSWORD, " +
                "EXAMPLE_ANDROID_KEY_ALIAS and EXAMPLE_ANDROID_KEY_PASSWORD to sign the example release."
        )
    }
}

android {
    namespace = "com.example.papyrus_reader_example"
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
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.papyrus_reader_example"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = rootProject.file(releaseStore!!)
                storePassword = releaseStorePassword
                keyAlias = releaseAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseKey) signingConfig = signingConfigs.getByName("release")
        }
    }
}

flutter {
    source = "../.."
}
