// Release preflight (QA round 5 Android L6), applied by build.gradle.kts. A release build
// checks what a store build needs, before compiling anything:
//  - the upload key (android/key.properties), else the build is signed with the debug key;
//  - Firebase: android/app/google-services.json, or the FIREBASE_* --dart-define values
//    (lib/firebase_options.dart), else the app stops at start (ConfigErrorApp);
//  - Google sign-in: google-services.json (default_web_client_id) or the
//    GOOGLE_SERVER_CLIENT_ID --dart-define, else sign-in with Google fails.
// The static web-preview data source (DATA_SOURCE=static) needs no Firebase.
//
// An app bundle (flutter build appbundle) only goes to Google Play, so a problem fails it;
// RELEASE_STRICT=0 allows it anyway (a local experiment). An APK (flutter run --release on
// your own phone) only warns, unless RELEASE_STRICT=1 (CI).

/// Flutter's --dart-define values: the `dart-defines` property, base64 KEY=VALUE entries.
fun dartDefines(): Map<String, String> =
    (project.findProperty("dart-defines") as String?).orEmpty()
        .split(",")
        .filter { it.isNotBlank() }
        .mapNotNull { runCatching { String(java.util.Base64.getDecoder().decode(it), Charsets.UTF_8) }.getOrNull() }
        .mapNotNull { e -> e.indexOf('=').takeIf { it > 0 }?.let { e.substring(0, it) to e.substring(it + 1) } }
        .toMap()

val releaseProblems: List<String> = buildList {
    if (!rootProject.file("key.properties").exists()) {
        add(
            "android/key.properties not found: the release would be signed with the DEBUG key, which Google Play rejects. " +
                "Create the upload key as described in app/README.md (Android release).",
        )
    }
    val defines = dartDefines()
    if (defines["DATA_SOURCE"] != "static" && !project.file("google-services.json").exists()) {
        val missing = listOf("FIREBASE_ANDROID_APP_ID", "FIREBASE_API_KEY_ANDROID", "FIREBASE_MESSAGING_SENDER_ID")
            .filter { defines[it].isNullOrBlank() }
        if (missing.isNotEmpty()) {
            add(
                "No Firebase config: no android/app/google-services.json and no --dart-define ${missing.joinToString()}. " +
                    "The app would stop at start (app/README.md, Firebase).",
            )
        }
        if (defines["GOOGLE_SERVER_CLIENT_ID"].isNullOrBlank()) {
            add(
                "No --dart-define GOOGLE_SERVER_CLIENT_ID (and no google-services.json): Google sign-in would fail. " +
                    "Use the project's Web OAuth client id (app/README.md, Firebase).",
            )
        }
    }
}

if (releaseProblems.isNotEmpty()) {
    // Plain values, so the task actions don't capture the script.
    val strictEnv = System.getenv("RELEASE_STRICT")
    val bundle = gradle.startParameter.taskNames.any { it.endsWith("bundleRelease") }
    val strict = strictEnv == "1" || (bundle && strictEnv != "0")
    val report = releaseProblems.joinToString("\n") { "  - $it" }
    val why = if (strictEnv == "1") "RELEASE_STRICT=1" else "an app bundle is for Google Play"
    val reported = java.util.concurrent.atomic.AtomicBoolean(false)
    tasks.configureEach {
        if (name == "preReleaseBuild" || name == "bundleRelease" || name == "assembleRelease") {
            doFirst {
                if (strict) {
                    throw GradleException("Release preflight failed ($why):\n$report\nSet RELEASE_STRICT=0 to build anyway (never for Google Play).")
                }
                if (reported.compareAndSet(false, true)) {
                    logger.warn("\n" + "!".repeat(100) + "\nWARNING: this release build is not fit for the stores:\n$report\n" + "!".repeat(100) + "\n")
                }
            }
        }
    }
}
