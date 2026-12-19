package com.solotube.solo_tube

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null

    // Route of a foreground notification whose tap started this activity; read once
    // by Dart (takeLaunchRoute) once the app is ready to navigate.
    private var launchRoute: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        createNotificationChannels()
        // Not again when the activity is recreated (rotation, process restore).
        if (savedInstanceState == null) launchRoute = takeRoute(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // lib/features/notifications/system_notifications.dart
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "show" -> {
                        show(call.argument<String>("title"), call.argument<String>("body"), call.argument<String>("route"))
                        result.success(null)
                    }
                    "openSettings" -> result.success(openNotificationSettings())
                    "takeLaunchRoute" -> {
                        result.success(launchRoute)
                        launchRoute = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
        configureInstallChannel(flutterEngine)
    }

    // lib/data/install_secrets.dart (InstallSecrets.updatedInPlace): whether this install
    // was updated since it was first installed. A build before the device id moved out of
    // the backed-up preferences left it there on this same phone (keep it); on a fresh
    // install it came with a backup of another phone (drop it). QA round 5 Android L7.
    private fun configureInstallChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, INSTALL_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "updatedInPlace" -> result.success(updatedInPlace())
                else -> result.notImplemented()
            }
        }
    }

    private fun updatedInPlace(): Boolean = try {
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(packageName, 0)
        }
        info.lastUpdateTime > info.firstInstallTime
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val route = takeRoute(intent) ?: return
        channel?.invokeMethod("opened", route)
    }

    override fun onDestroy() {
        channel?.setMethodCallHandler(null)
        channel = null
        super.onDestroy()
    }

    // New-video alerts from followed channels (wave 2). The backend sends pushes on
    // this channel id; it is also the manifest's default FCM channel.
    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            NEW_VIDEOS,
            "New videos",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply { description = "New videos from channels you follow" }
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    // FCM shows nothing for a push that arrives while the app is open; Dart forwards it
    // here so it appears like a background one. A tap comes back through onNewIntent.
    private fun show(title: String?, body: String?, route: String?) {
        if (title.isNullOrEmpty() && body.isNullOrEmpty()) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val id = (route ?: title ?: body).hashCode()
        val tap = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            if (route != null) putExtra(EXTRA_ROUTE, route)
        }
        val pending = PendingIntent.getActivity(
            this,
            id,
            tap,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, NEW_VIDEOS)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_stat_solotube)
            .setColor(getColor(R.color.notification_accent))
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build()
        getSystemService(NotificationManager::class.java).notify(id, notification)
    }

    // The app's notification settings, for a permission the system no longer asks for
    // (denied twice on Android 13+). Falls back to the app's details page.
    private fun openNotificationSettings(): Boolean {
        val intents = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            intents += Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        }
        intents += Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
        for (intent in intents) {
            try {
                startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return true
            } catch (e: android.content.ActivityNotFoundException) {
                // Not on this device: try the next screen.
            }
        }
        return false
    }

    private fun takeRoute(intent: Intent?): String? {
        val route = intent?.getStringExtra(EXTRA_ROUTE) ?: return null
        intent.removeExtra(EXTRA_ROUTE)
        return route.takeIf { it.startsWith("/") }
    }

    private companion object {
        const val CHANNEL = "solotube/notifications"
        const val INSTALL_CHANNEL = "solotube/install"
        const val NEW_VIDEOS = "new_videos"
        const val EXTRA_ROUTE = "solotube.route"
    }
}
