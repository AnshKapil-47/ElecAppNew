import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing details live in android/key.properties (never committed).
// See android/key.properties.example for the format.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKey = keystorePropertiesFile.exists()
if (hasReleaseKey) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

// Per-customer branding written by tools/build_customer.ps1 (git-ignored; absent
// for a plain dev build). Java .properties file: non-ASCII text is stored escaped.
val customerProperties = Properties()
val customerPropertiesFile = rootProject.file("customer.properties")
if (customerPropertiesFile.exists()) {
    customerPropertiesFile.inputStream().use { customerProperties.load(it) }
}

android {
    buildFeatures {
        resValues = true // launch_background_color (see defaultConfig)
    }

    namespace = "com.elecsarthi.elecsarthi"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    // The bundled database is SQLCipher-encrypted, so it cannot be compressed.
    // Keeping it stored (not deflated) lets the app read its exact size and
    // stream-copy it quickly on first launch.
    androidResources {
        noCompress += "enc"
    }

    lint {
        // Play Store rule only (target API >= 33); this app is sideloaded with targetSdk 30 on purpose.
        disable += "ExpiredTargetSdkVersion"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.elecsarthi.elecsarthi"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        // Deliberately 30 (Android 11), NOT the latest: with target 30 the legacy BLUETOOTH /
        // BLUETOOTH_ADMIN permissions are install-time grants on every Android version, so the
        // app never shows a permission dialog. The app is sideloaded (no Play Store target-API rule).
        targetSdk = 30
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // The name under the launcher icon (customer.properties: appLabel).
        manifestPlaceholders["appLabel"] =
            customerProperties.getProperty("appLabel") ?: "ElecSarthi"
        // Native launch screen colour = the customer's theme colour (no white flash).
        resValue(
            "color", "launch_background_color",
            customerProperties.getProperty("themeColor") ?: "#3949AB"
        )
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                fun prop(name: String): String =
                    keystoreProperties.getProperty(name)?.takeIf { it.isNotBlank() }
                        ?: throw GradleException("android/key.properties is missing '$name'")
                keyAlias = prop("keyAlias")
                keyPassword = prop("keyPassword")
                storePassword = prop("storePassword")
                // Relative paths are relative to android/app/.
                storeFile = file(prop("storeFile")).also {
                    if (!it.exists()) {
                        throw GradleException("Keystore not found: ${it.absolutePath}")
                    }
                }
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseKey) {
                signingConfig = signingConfigs.getByName("release")
            } else if (System.getenv("ELECSARTHI_CUSTOMER_BUILD") == "1") {
                // build_customer.ps1 sets this: a customer APK is never signed with the debug key.
                throw GradleException(
                    "android/key.properties is missing. Customer builds must be signed with the " +
                        "official ElecSarthi keystore (run setup_builder.bat)."
                )
            } else {
                // No key.properties yet: fall back to the debug key so the build
                // still works. Such an APK must NOT be given to customers.
                signingConfig = signingConfigs.getByName("debug")
                logger.warn(
                    "WARNING: android/key.properties not found - this release build is " +
                        "signed with the DEBUG key. Do not distribute it."
                )
            }
            // Shrink code and resources; rules for the plugins are in proguard-rules.pro.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
