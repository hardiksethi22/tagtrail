package com.tagtrail.data

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.tagtrail.MainActivity
import com.tagtrail.R
import com.tagtrail.core.MovementAlert
import java.util.Locale
import kotlin.math.roundToInt

object MovementNotifier {
    const val CHANNEL_ID = "movement_alerts"
    const val EXTRA_DEVICE_ID = "com.tagtrail.extra.MOVEMENT_DEVICE_ID"

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Movement Alerts",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "Alerts when an auto-polled tracker moves continuously or jumps noticeably."
        }
        manager.createNotificationChannel(channel)
    }

    fun hasPermission(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            NotificationManagerCompat.from(context).areNotificationsEnabled()
        }
    }

    fun notify(context: Context, alert: MovementAlert): Boolean {
        ensureChannel(context)
        if (!hasPermission(context)) return false

        val distanceText = formatDistance(alert.totalDistanceMeters)
        val title = if (alert.isSingleJump) {
            "${alert.deviceName} moved"
        } else {
            "${alert.deviceName} is moving"
        }
        val body = if (alert.isSingleJump) {
            "Moved about $distanceText since the previous sighting."
        } else {
            "Moved about $distanceText across ${alert.stepCount} consecutive sightings."
        }

        val openIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(EXTRA_DEVICE_ID, alert.deviceId)
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            alert.deviceId.hashCode(),
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(title)
            .setContentText(body)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()

        return runCatching {
            NotificationManagerCompat.from(context).notify(alert.deviceId.hashCode(), notification)
            true
        }.getOrDefault(false)
    }

    private fun formatDistance(meters: Double): String = if (meters >= 1_000.0) {
        String.format(Locale.US, "%.1f km", meters / 1_000.0)
    } else {
        "${meters.roundToInt()} m"
    }
}
