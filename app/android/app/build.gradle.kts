import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Firebase (sign-in, push): app/google-services.json from the Firebase console, when it is
// there. Without it the app reads FIREBASE_* --dart-define values (lib/firebase_options.dart),
// so builds without the file still work. See app/README.md "Android release".
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

// Release signing: android/key.properties (never committed) names the upload keystore.
//   storeFile=/absolute/or/android-relative/path/upload-keystore.jks
//   storePassword=...
//   keyAlias=upload
//   keyPassword=...
// Without it a release build is signed with the debug key so `flutter run --release`
// works locally, with a warning; with RELEASE_STRICT=1 (CI) the release build fails.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKey = keystorePropertiesFile.exists()
if (hasReleaseKey) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}
val releaseStrict = System.getenv("RELEASE_STRICT") == "1"

fun keystoreProperty(name: String): String =
    keystoreProperties.getProperty(name)?.takeIf { it.isNotBlank() }
        ?: throw GradleException("android/key.properties: '$name' is missing (see app/README.md, Android release).")

android {
    namespace = "com.solotube.solo_tube"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Play package name: also in the backend's app-links config (assetlinks.json,
        // ANDROID_PACKAGE) and AppConfig.androidPackage. Never change it after the first
        // Play upload.
        applicationId = "com.solotube.solo_tube"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // From pubspec.yaml `version: name+code`.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Host of share and invite links (app links, wave 3): `-Psolotube.linkHost=watchsolotube.com`
        // or android/gradle.properties. Must match SHARE_BASE / SHARE_BASE_URL.
        manifestPlaceholders["linkHost"] = (project.findProperty("solotube.linkHost") as String?) ?: "solotube-preview.web.app"
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = rootProject.file(keystoreProperty("storeFile"))
                storePassword = keystoreProperty("storePassword")
                keyAlias = keystoreProperty("keyAlias")
                keyPassword = keystoreProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
        }
    }
}

// No upload key: fail release builds in CI (RELEASE_STRICT=1), warn loudly otherwise.
// Only release tasks are affected; debug builds never need key.properties.
if (!hasReleaseKey) {
    val strict = releaseStrict // a plain value, so the task action doesn't capture the script
    tasks.configureEach {
        if (name == "preReleaseBuild" || name == "bundleRelease" || name == "assembleRelease") {
            doFirst {
                val message = "android/key.properties not found: this release build is signed with the DEBUG key. " +
                    "Google Play rejects it. Create the upload key as described in app/README.md (Android release)."
                if (strict) throw GradleException("RELEASE_STRICT=1: $message")
                logger.warn("\n" + "!".repeat(100) + "\nWARNING: $message\n" + "!".repeat(100) + "\n")
            }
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
