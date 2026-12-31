package com.tagtrail.core

import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

object Formatters {
    fun reportRelativeTime(sighting: Sighting, nowMs: Long = System.currentTimeMillis()): String {
        val prefix = if (sighting.providerTimestampMs == null) "Recorded" else "Reported"
        return "$prefix ${relativeTime(sighting.effectiveTimeMs, nowMs)}"
    }

    fun relativeTime(epochMs: Long, nowMs: Long = System.currentTimeMillis()): String {
        val deltaMs = nowMs - epochMs
        val absDeltaMs = if (deltaMs == Long.MIN_VALUE) Long.MAX_VALUE else abs(deltaMs)
        val absSeconds = absDeltaMs / 1000L
        val future = deltaMs < -5_000L
        val targetYear = Calendar.getInstance().apply { timeInMillis = epochMs }.get(Calendar.YEAR)
        val currentYear = Calendar.getInstance().apply { timeInMillis = nowMs }.get(Calendar.YEAR)
        if (absSeconds >= 7 * 86_400L || targetYear != currentYear) {
            val fmt = SimpleDateFormat("MMM d, yyyy", Locale.getDefault())
            return fmt.format(Date(epochMs))
        }
        val label = when {
            absSeconds < 45L -> return if (future) "In a moment" else "Just now"
            absSeconds < 90L -> "1m"
            absSeconds < 3_600L -> "${absSeconds / 60L}m"
            absSeconds < 5_400L -> "1h"
            absSeconds < 86_400L -> "${absSeconds / 3_600L}h"
            absSeconds < 129_600L -> "1d"
            else -> "${absSeconds / 86_400L}d"
        }
        return if (future) "in $label" else "$label ago"
    }

    fun absoluteTime(epochMs: Long): String {
        val fmt = SimpleDateFormat("MMM d, yyyy 'at' h:mm a", Locale.getDefault())
        return fmt.format(Date(epochMs))
    }

    fun dayHeader(epochMs: Long, nowMs: Long = System.currentTimeMillis()): String {
        val target = Calendar.getInstance().apply { timeInMillis = epochMs }
        val today = Calendar.getInstance().apply { timeInMillis = nowMs }
        val sameDay = target.get(Calendar.YEAR) == today.get(Calendar.YEAR) &&
            target.get(Calendar.DAY_OF_YEAR) == today.get(Calendar.DAY_OF_YEAR)
        if (sameDay) return "Today"

        val yesterday = Calendar.getInstance().apply {
            timeInMillis = nowMs
            add(Calendar.DAY_OF_YEAR, -1)
        }
        val isYesterday = target.get(Calendar.YEAR) == yesterday.get(Calendar.YEAR) &&
            target.get(Calendar.DAY_OF_YEAR) == yesterday.get(Calendar.DAY_OF_YEAR)
        if (isYesterday) return "Yesterday"

        val pattern = if (target.get(Calendar.YEAR) == today.get(Calendar.YEAR)) {
            "EEEE, MMM d"
        } else {
            "MMM d, yyyy"
        }
        return SimpleDateFormat(pattern, Locale.getDefault()).format(Date(epochMs))
    }

    fun coordinates(lat: Double, lon: Double): String {
        val latDir = if (lat >= 0) "N" else "S"
        val lonDir = if (lon >= 0) "E" else "W"
        return String.format(Locale.US, "%.5f° %s, %.5f° %s", abs(lat), latDir, abs(lon), lonDir)
    }

    fun accuracy(meters: Double?): String? {
        if (meters == null || !meters.isFinite() || meters < 0.0) return null
        return if (meters >= 1000.0) {
            String.format(Locale.US, "±%.1f km", meters / 1000.0)
        } else {
            "±${meters.roundToInt()} m"
        }
    }
}
