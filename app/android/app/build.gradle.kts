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
// Without it a release APK is signed with the debug key so `flutter run --release`
// works locally, with a warning; an app bundle fails (see the release preflight below).
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKey = keystorePropertiesFile.exists()
if (hasReleaseKey) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

fun keystoreProperty(name: String): String =
    keystoreProperties.getProperty(name)?.takeIf { it.isNotBlank() }
        ?: throw GradleException("android/key.properties: '$name' is missing (see app/README.md, Android release).")

android {
    namespace = "com.solotube.solo_tube"

    // The lint that runs inside every release build (lintVitalAnalyzeRelease) crashes
    // in this AGP/Kotlin toolchain ("bug in lint": the K2 analysis of Gradle Kotlin
    // scripts and plugin sources), which fails every release build. It is turned off
    // for release builds only; the code itself is checked by flutter analyze and the
    // tests, and full lint can still be run by hand (./gradlew :app:lintDebug).
    lint {
        checkReleaseBuilds = false
    }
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
        // or android/gradle.properties. Must match SHARE_BASE / SHARE_BASE_URL (the release
        // preflight checks SHARE_BASE).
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

// Release preflight: a release build checks the upload key, Firebase and Google sign-in
// config before compiling anything (release_preflight.gradle.kts).
apply(from = "release_preflight.gradle.kts")

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
