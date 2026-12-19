// Release preflight (QA round 5 Android L6), applied by build.gradle.kts. A release build
// checks what a store build needs, before compiling anything:
//  - the upload key (android/key.properties), else the build is signed with the debug key;
//  - Firebase: android/app/google-services.json, or the FIREBASE_* --dart-define values
//    (lib/firebase_options.dart), else the app stops at start (ConfigErrorApp);
//  - Google sign-in: google-services.json (default_web_client_id) or the
//    GOOGLE_SERVER_CLIENT_ID --dart-define, else sign-in with Google fails;
//  - the backend: an https:// API_BASE --dart-define, else the app talks to the
//    emulator's dev host (http://10.0.2.2:8080), which no phone reaches and release
//    builds block as cleartext (QA round 6 Android N5);
//  - share links: SHARE_BASE (default https://solotube-preview.web.app, AppConfig.shareBase)
//    must be https:// on the same host as -Psolotube.linkHost (the app-links host in the
//    manifest), else shared and invite links don't open the app;
//  - the public site: SITE_BASE (default https://solotube-preview.web.app,
//    AppConfig.siteBase: Terms, Privacy, support) must be https://, else those links
//    open over cleartext or not at all (QA round 7 Android L9).
// The static web-preview data source (DATA_SOURCE=static) needs no Firebase and no backend.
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

/// Defaults shared with build.gradle.kts (linkHost) and lib/core/config.dart (SHARE_BASE).
val defaultLinkHost = "solotube-preview.web.app"
val defaultShareBase = "https://solotube-preview.web.app"
val defaultSiteBase = "https://solotube-preview.web.app"

fun httpsHost(url: String): String? =
    runCatching { java.net.URI(url) }.getOrNull()?.takeIf { it.scheme == "https" && !it.host.isNullOrBlank() }?.host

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
        val api = defines["API_BASE"].orEmpty()
        if (httpsHost(api) == null) {
            add(
                (if (api.isBlank()) "No --dart-define API_BASE" else "API_BASE=$api is not an https:// URL") +
                    ": the app would call the emulator's dev backend (http://10.0.2.2:8080) and reach no server. " +
                    "Pass --dart-define=API_BASE=https://<api host> (app/README.md, Android release).",
            )
        }
    }
    val share = defines["SHARE_BASE"]?.takeIf { it.isNotBlank() } ?: defaultShareBase
    val linkHost = (project.findProperty("solotube.linkHost") as String?)?.takeIf { it.isNotBlank() } ?: defaultLinkHost
    val shareHost = httpsHost(share)
    if (shareHost == null) {
        add("SHARE_BASE=$share is not an https:// URL: share and invite links would not open the app.")
    } else if (!shareHost.equals(linkHost, ignoreCase = true)) {
        add(
            "SHARE_BASE host $shareHost differs from the app-links host $linkHost (-Psolotube.linkHost): " +
                "shared and invite links would open the browser, not the app. Use the same host for both.",
        )
    }
    val site = defines["SITE_BASE"]?.takeIf { it.isNotBlank() } ?: defaultSiteBase
    if (httpsHost(site) == null) {
        add("SITE_BASE=$site is not an https:// URL: Terms, Privacy Policy and support links would not open.")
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
