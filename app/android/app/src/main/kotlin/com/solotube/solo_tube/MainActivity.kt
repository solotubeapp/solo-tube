package com.solotube.solo_tube

import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        createNotificationChannels()
    }

    // New-video alerts from followed channels (wave 2). The backend sends pushes on
    // this channel id; it is also the manifest's default FCM channel.
    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            "new_videos",
            "New videos",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply { description = "New videos from channels you follow" }
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }
}
