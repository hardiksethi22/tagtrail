package com.tagtrail.core

import kotlin.math.max

enum class MovementSensitivity(
    val label: String,
    val minStepMeters: Double,
    val minSingleJumpMeters: Double,
    val windowMs: Long = 3_600_000L,
    val cooldownMs: Long = 900_000L,
) {
    SENSITIVE("Sensitive", minStepMeters = 60.0, minSingleJumpMeters = 150.0),
    BALANCED("Balanced", minStepMeters = 100.0, minSingleJumpMeters = 300.0),
    LARGE("Large", minStepMeters = 250.0, minSingleJumpMeters = 750.0),
}

data class MovementAlert(
    val deviceId: String,
    val deviceName: String,
    val triggerSightingId: String,
    val totalDistanceMeters: Double,
    val stepCount: Int,
    val detectedAtMs: Long,
    val isSingleJump: Boolean,
)

object MovementDetector {
    fun detect(
        device: TrackerDevice,
        observations: List<Sighting>,
        sensitivity: MovementSensitivity,
        lastNotifiedSightingId: String? = null,
        lastNotifiedAtMs: Long? = null,
        nowMs: Long = System.currentTimeMillis(),
    ): MovementAlert? {
        if (!device.trackingEnabled) return null
        if (lastNotifiedAtMs != null && nowMs - lastNotifiedAtMs < sensitivity.cooldownMs) return null

        val cutoffMs = nowMs - sensitivity.windowMs
        val recent = observations
            .asSequence()
            .filter {
                it.kind == SightingKind.GEOGRAPHIC &&
                    it.latitude != null &&
                    it.longitude != null &&
                    it.effectiveTimeMs >= cutoffMs
            }
            .sortedWith(compareBy<Sighting> { it.effectiveTimeMs }.thenBy { it.id })
            .toList()

        if (recent.size < 2) return null

        val latest = recent.last()
        if (lastNotifiedSightingId != null && latest.id == lastNotifiedSightingId) return null

        val startIndex = if (lastNotifiedSightingId != null) {
            val idx = recent.indexOfFirst { it.id == lastNotifiedSightingId }
            if (idx >= 0) idx else 0
        } else {
            0
        }
        if (recent.size - startIndex < 2) return null

        var consecutiveSteps = 0
        var runDistance = 0.0
        var bestRunSteps = 0
        var bestRunDistance = 0.0
        var largestJump = 0.0

        for (i in startIndex + 1 until recent.size) {
            val prev = recent[i - 1]
            val curr = recent[i]
            val distance = Simplifier.distance(prev, curr)
            if (distance == null) {
                consecutiveSteps = 0
                runDistance = 0.0
                continue
            }
            val uncertainty = max(
                prev.accuracy?.takeIf { it.isFinite() && it >= 0.0 } ?: 0.0,
                curr.accuracy?.takeIf { it.isFinite() && it >= 0.0 } ?: 0.0,
            )
            val effectiveStep = max(sensitivity.minStepMeters, uncertainty)
            val effectiveJump = max(sensitivity.minSingleJumpMeters, uncertainty)

            if (distance >= effectiveJump && distance > largestJump) {
                largestJump = distance
            }

            if (distance >= effectiveStep) {
                consecutiveSteps += 1
                runDistance += distance
                if (
                    consecutiveSteps > bestRunSteps ||
                    (consecutiveSteps == bestRunSteps && runDistance > bestRunDistance)
                ) {
                    bestRunSteps = consecutiveSteps
                    bestRunDistance = runDistance
                }
            } else {
                consecutiveSteps = 0
                runDistance = 0.0
            }
        }

        return when {
            bestRunSteps >= 2 -> MovementAlert(
                deviceId = device.id,
                deviceName = device.name,
                triggerSightingId = latest.id,
                totalDistanceMeters = bestRunDistance,
                stepCount = bestRunSteps,
                detectedAtMs = nowMs,
                isSingleJump = false,
            )
            largestJump > 0.0 -> MovementAlert(
                deviceId = device.id,
                deviceName = device.name,
                triggerSightingId = latest.id,
                totalDistanceMeters = largestJump,
                stepCount = 1,
                detectedAtMs = nowMs,
                isSingleJump = true,
            )
            else -> null
        }
    }
}
