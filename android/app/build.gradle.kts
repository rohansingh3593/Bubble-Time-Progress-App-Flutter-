import org.jetbrains.kotlin.gradle.dsl.JvmTarget
plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val momentumStorePath =
    providers.environmentVariable("MOMENTUM_KEYSTORE_PATH").orNull

val momentumStorePassword =
    providers.environmentVariable("MOMENTUM_KEYSTORE_PASSWORD").orNull

val momentumKeyAlias =
    providers.environmentVariable("MOMENTUM_KEY_ALIAS").orNull

val momentumKeyPassword =
    providers.environmentVariable("MOMENTUM_KEY_PASSWORD").orNull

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
        applicationId = "com.example.momentum.production"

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

    signingConfigs {
        create("production") {
            storeType = "PKCS12"

            storeFile = momentumStorePath?.let { file(it) }

            storePassword = momentumStorePassword

            keyAlias = momentumKeyAlias

            keyPassword = momentumKeyPassword
        }
    }


    buildTypes {
        debug {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
        }

        release {
            signingConfig = signingConfigs.getByName("production")
        }
    }

}

tasks.configureEach {
    if (
        name.startsWith("pre") &&
        name.endsWith("ReleaseBuild")
    ) {
        doFirst {
            require(!momentumStorePath.isNullOrBlank()) {
                "Production keystore path is missing."
            }

            require(file(momentumStorePath!!).isFile) {
                "Production keystore file does not exist."
            }

            require(!momentumStorePassword.isNullOrBlank()) {
                "Production keystore password is missing."
            }

            require(!momentumKeyAlias.isNullOrBlank()) {
                "Production key alias is missing."
            }

            require(!momentumKeyPassword.isNullOrBlank()) {
                "Production key password is missing."
            }
        }
    }
}

flutter {
    source = "../.."
}
