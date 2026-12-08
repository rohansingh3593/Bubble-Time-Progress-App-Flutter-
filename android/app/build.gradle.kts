import org.jetbrains.kotlin.gradle.dsl.JvmTarget
plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.momentum"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlin {
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
    }


    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.momentum.recovery"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }



    flavorDimensions += "environment"
    productFlavors {
        create("safe") {
            dimension = "environment"
        }
    }

    val existingDebugKeystore = providers.environmentVariable("MOMENTUM_ANDROID_DEBUG_KEYSTORE").orNull
    if (!existingDebugKeystore.isNullOrBlank()) {
        val keystoreFile = file(existingDebugKeystore)
        require(keystoreFile.isFile) { "Android debug keystore file not found: $keystoreFile" }
        signingConfigs.getByName("debug").storeFile = keystoreFile
    }

    buildTypes {
        release {
            // Safe APKs use the same debug signing identity in both build modes.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}
