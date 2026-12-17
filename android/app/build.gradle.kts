import groovy.json.JsonSlurper
import java.security.MessageDigest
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

val magicAndroidLibraries = providers.environmentVariable("MOMENTUM_MAGIC_ANDROID_LIBS").orNull

android {
    namespace = "com.example.momentum"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = providers.gradleProperty("momentum.ndkVersion").get()

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlin {
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
    }

    if (!magicAndroidLibraries.isNullOrBlank()) {
        sourceSets.getByName("main").jniLibs.srcDir(magicAndroidLibraries)
    }

    defaultConfig {
        applicationId = "com.example.momentum"
        manifestPlaceholders["appLabel"] = "Momentum"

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
        create("recovery") {
            dimension = "environment"
            applicationIdSuffix = ".recovery"
            manifestPlaceholders["appLabel"] = "Momentum Recovery"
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
            storeType = providers.environmentVariable("MOMENTUM_KEYSTORE_TYPE")
                .orElse("PKCS12").get()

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

val dartTarget = providers.gradleProperty("target").orElse("lib/main.dart")
val voiceDirectory = file("../../assets/offline_voice")
val voiceManifest = voiceDirectory.resolve("manifest.json")
val voiceFiles = listOf("encoder.int8.onnx", "decoder.int8.onnx", "tokens.txt")
    .map { voiceDirectory.resolve(it) }
val verifyOfflineVoiceAssets = tasks.register("verifyOfflineVoiceAssets") {
    inputs.files(listOf(voiceManifest) + voiceFiles)
    doLast {
        val prepare = "Run python tool/prepare_voice_model.py from the repository root."
        require(voiceManifest.isFile) { "Offline voice manifest is missing. $prepare" }
        val manifest = JsonSlurper().parse(voiceManifest) as Map<*, *>
        val entries = manifest["files"] as Map<*, *>
        for (asset in voiceFiles) {
            val expected = entries[asset.name] as? Map<*, *>
            require(expected != null && asset.isFile && asset.length() == (expected["bytes"] as Number).toLong()) {
                "Offline voice asset ${asset.name} is missing or incomplete. $prepare"
            }
            val digest = MessageDigest.getInstance("SHA-256")
            asset.inputStream().buffered().use { stream ->
                val buffer = ByteArray(64 * 1024)
                var count = stream.read(buffer)
                while (count != -1) {
                    digest.update(buffer, 0, count)
                    count = stream.read(buffer)
                }
            }
            val actual = digest.digest().joinToString("") { "%02x".format(it) }
            require(actual == expected["sha256"]) {
                "Offline voice asset ${asset.name} failed SHA-256 verification. $prepare"
            }
        }
    }
}

tasks.configureEach {
    if (name.startsWith("compileFlutterBuild")) {
        dependsOn(verifyOfflineVoiceAssets)
    }
    if (name.matches(Regex("pre(Safe|Recovery)(Debug|Profile|Release)Build"))) {
        val recoveryVariant = name.startsWith("preRecovery")
        doFirst {
            val target = dartTarget.get().replace('\\', '/')
            val recoveryTarget = target == "lib/recovery_main.dart" ||
                target.endsWith("/lib/recovery_main.dart")
            require(recoveryVariant == recoveryTarget) {
                "Use --flavor recovery --target lib/recovery_main.dart for Momentum Recovery."
            }
        }
    }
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
