import groovy.json.JsonSlurper
import java.security.MessageDigest
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

data class ApkSigningInputs(
    val storePath: String?,
    val storeType: String,
    val storePassword: String?,
    val keyAlias: String?,
    val keyPassword: String?,
)

fun signingInputs(prefix: String) = ApkSigningInputs(
    providers.environmentVariable("${prefix}KEYSTORE_PATH").orNull,
    providers.environmentVariable("${prefix}KEYSTORE_TYPE").orElse("PKCS12").get(),
    providers.environmentVariable("${prefix}KEYSTORE_PASSWORD").orNull,
    providers.environmentVariable("${prefix}KEY_ALIAS").orNull,
    providers.environmentVariable("${prefix}KEY_PASSWORD").orNull,
)

val releaseSigning = mapOf(
    "recovery" to signingInputs("MOMENTUM_RECOVERY_"),
    "upgrade" to signingInputs("MOMENTUM_UPGRADE_"),
)

val magicAndroidLibraries = providers.environmentVariable("MOMENTUM_MAGIC_ANDROID_LIBS").orNull
val productionCommit = providers.environmentVariable("MOMENTUM_RELEASE_COMMIT").orElse("")

// There is deliberately no default public ID. Keep every legacy task usable
// without a Play account, and never fall back to the legacy application ID.
val playId = providers.environmentVariable("MOMENTUM_PLAY_APPLICATION_ID").orNull
val playMode = providers.environmentVariable("MOMENTUM_PLAY_MODE").orNull
if (playMode != null) {
    val selectedId = requireNotNull(playId)
    require(selectedId.length <= 223 &&
        selectedId.matches(Regex("[a-z][a-z0-9_]*(?:[.][a-z][a-z0-9_]*)+")) &&
        !selectedId.startsWith("com.example.") &&
        selectedId.substringAfterLast('.') !in setOf("dev", "profile", "recovery", "upgrade", "test") &&
        when (playMode) {
            "disposable" -> selectedId == "org.momentumqa.playfixture"
            "confirmed" -> !selectedId.startsWith("org.momentumqa.")
            else -> false
        }) { "Play requires a distinct, approved package or the exact disposable QA ID." }
}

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


    val existingDebugKeystore = providers.environmentVariable("MOMENTUM_ANDROID_DEBUG_KEYSTORE").orNull
    if (!existingDebugKeystore.isNullOrBlank()) {
        signingConfigs.getByName("debug").storeFile = file(existingDebugKeystore)
    }

    signingConfigs {
        releaseSigning.forEach { (flavor, inputs) ->
            create("${flavor}ReleaseKey") {
                storeType = inputs.storeType
                storeFile = inputs.storePath?.let { file(it) }
                storePassword = inputs.storePassword
                keyAlias = inputs.keyAlias
                keyPassword = inputs.keyPassword
            }
        }
    }

    flavorDimensions += "environment"
    productFlavors {
        create("safe") {
            dimension = "environment"
            manifestPlaceholders["momentumSourceCommit"] = productionCommit.get()
        }
        if (playMode != null) {
            create("play") {
                dimension = "environment"
                applicationId = requireNotNull(playId)
                manifestPlaceholders["momentumSourceCommit"] = productionCommit.get()
            }
        }
        create("recovery") {
            dimension = "environment"
            signingConfig = signingConfigs.getByName("recoveryReleaseKey")
            applicationIdSuffix = ".recovery"
            manifestPlaceholders["appLabel"] = "Momentum Recovery"
        }
        create("upgrade") {
            dimension = "environment"
            signingConfig = signingConfigs.getByName("upgradeReleaseKey")
            applicationIdSuffix = ".upgrade"
            manifestPlaceholders["appLabel"] = "Momentum Upgrade QA"
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
        }

        getByName("profile") {
            applicationIdSuffix = ".profile"
            versionNameSuffix = "-profile"
        }
    }

}

androidComponents {
    beforeVariants(selector().all()) { variant ->
        if (variant.productFlavors.single().second == "play" && variant.buildType != "release") {
            variant.enable = false
        }
    }
    onVariants(selector().all()) { variant ->
        val flavor = variant.productFlavors.single().second
        val flavorSuffix = when (flavor) {
            "safe", "play" -> ""
            "recovery" -> ".recovery"
            "upgrade" -> ".upgrade"
            else -> error("Assign an isolated application ID before adding a Momentum flavor.")
        }
        val buildSuffix = when (variant.buildType) {
            "release" -> ""
            "debug" -> ".dev"
            "profile" -> ".profile"
            else -> error("Assign an isolated application ID before adding a Momentum build type.")
        }
        val expectedId = if (flavor == "play") requireNotNull(playId)
            else "com.example.momentum$flavorSuffix$buildSuffix"
        val variantName = variant.name.replaceFirstChar { it.uppercaseChar() }
        val checkApplicationId = tasks.register("verify${variantName}ApplicationId") {
            inputs.property("applicationId", variant.applicationId)
            doLast {
                require(inputs.properties.getValue("applicationId") == expectedId) {
                    "The $variantName variant must use application ID $expectedId."
                }
            }
        }
        tasks.matching { it.name == "pre${variantName}Build" }.configureEach {
            dependsOn(checkApplicationId)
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
    if (name.matches(Regex("pre(Safe|Play|Recovery|Upgrade)(Debug|Profile|Release)Build"))) {
        val recoveryVariant = name.startsWith("preRecovery")
        val upgradeVariant = name.startsWith("preUpgrade")
        doFirst {
            val target = dartTarget.get().replace('\\', '/')
            val recoveryTarget = target == "lib/recovery_main.dart" ||
                target.endsWith("/lib/recovery_main.dart")
            require(recoveryVariant == recoveryTarget) {
                "Use --flavor recovery --target lib/recovery_main.dart for Momentum Recovery."
            }
            val fixtureTarget = target == "tool/ci/android_upgrade_fixture.dart" ||
                target.endsWith("/tool/ci/android_upgrade_fixture.dart")
            require(upgradeVariant || !fixtureTarget) {
                "The synthetic storage fixture may run only in the isolated upgrade flavor."
            }
            if (name == "preSafeReleaseBuild" || name == "prePlayReleaseBuild") {
                require(target == "lib/main.dart" || target.endsWith("/lib/main.dart")) {
                    "Production builds must use the Momentum application entry point."
                }
            }
        }
    }
    if (name == "preSafeReleaseBuild" || name == "prePlayReleaseBuild") {
        doFirst {
            val reservedName = providers.environmentVariable("MOMENTUM_RELEASE_VERSION_NAME").orNull
            val reservedCode = providers.environmentVariable("MOMENTUM_RELEASE_VERSION_CODE").orNull?.toIntOrNull()
            require(reservedName != null && reservedName.matches(Regex("[0-9]+\\.[0-9]+\\.[0-9]+")) &&
                reservedCode != null && reservedCode in 1..2100000000 &&
                flutter.versionName == reservedName && flutter.versionCode == reservedCode) {
                "Production version must match the GitHub release reservation."
            }
            require(productionCommit.get().matches(Regex("[a-f0-9]{40}"))) {
                "Production release requires the full approved Git commit SHA."
            }
        }
    }
    val releaseVariant = Regex("pre(Recovery|Upgrade)ReleaseBuild").matchEntire(name)
    if (releaseVariant != null) {
        val flavor = releaseVariant.groupValues[1].lowercase()
        val inputs = releaseSigning.getValue(flavor)
        doFirst {
            val storePath = inputs.storePath
            val storePassword = inputs.storePassword
            val keyAlias = inputs.keyAlias
            val keyPassword = inputs.keyPassword
            require(!storePath.isNullOrBlank() && file(storePath).isFile &&
                !storePassword.isNullOrBlank() && !keyAlias.isNullOrBlank() &&
                !keyPassword.isNullOrBlank()) {
                "The $flavor release requires an explicit keystore, alias and passwords."
            }
        }
    }
}

flutter {
    source = "../.."
}
