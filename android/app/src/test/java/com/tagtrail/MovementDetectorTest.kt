package com.tagtrail

import com.tagtrail.core.MovementDetector
import com.tagtrail.core.MovementSensitivity
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingKind
import com.tagtrail.core.TrackerDevice
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MovementDetectorTest {
    // 1 degree latitude is ~111,195 m -> 1 meter ~ 0.0000089932 deg
    private val baseLat = 37.7749
    private val baseLon = -122.4194
    private val baseTimeMs = 1_735_000_000_000L

    private fun latAtNorthMeters(meters: Double): Double = baseLat + (meters / 111_194.9)

    private fun device(trackingEnabled: Boolean = true) = TrackerDevice(
        id = "google:tag-1",
        profileId = "google-live",
        canonicId = "tag-1",
        name = "Keys",
        network = "Google Find Hub",
        trackingEnabled = trackingEnabled,
    )

    private fun ping(
        id: String,
        northMeters: Double,
        timeMs: Long,
        accuracy: Double? = 15.0,
    ) = Sighting(
        id = id,
        deviceId = "google:tag-1",
        kind = SightingKind.GEOGRAPHIC,
        latitude = latAtNorthMeters(northMeters),
        longitude = baseLon,
        accuracy = accuracy,
        providerTimestampMs = timeMs,
        timestampProvenance = "provider",
        ingestedAtMs = timeMs + 500L,
        source = "google-find-my",
    )

    @Test
    fun detectsTwoConsecutiveMovesWithinWindow() {
        val sightings = listOf(
            ping("s1", 0.0, baseTimeMs - 1_200_000L),
            ping("s2", 120.0, baseTimeMs - 600_000L),
            ping("s3", 250.0, baseTimeMs - 60_000L),
        )
        val alert = MovementDetector.detect(
            device = device(),
            observations = sightings,
            sensitivity = MovementSensitivity.BALANCED,
            nowMs = baseTimeMs,
        )
        assertNotNull(alert)
        assertFalse(alert!!.isSingleJump)
        assertEquals(2, alert.stepCount)
        assertEquals("s3", alert.triggerSightingId)
        assertEquals(250.0, alert.totalDistanceMeters, 5.0)
    }

    @Test
    fun detectsSingleLargeJump() {
        val sightings = listOf(
            ping("s1", 0.0, baseTimeMs - 600_000L),
            ping("s2", 340.0, baseTimeMs - 60_000L),
        )
        val alert = MovementDetector.detect(
            device = device(),
            observations = sightings,
            sensitivity = MovementSensitivity.BALANCED,
            nowMs = baseTimeMs,
        )
        assertNotNull(alert)
        assertTrue(alert!!.isSingleJump)
        assertEquals(1, alert.stepCount)
        assertEquals("s2", alert.triggerSightingId)
        assertEquals(340.0, alert.totalDistanceMeters, 5.0)
    }

    @Test
    fun suppressesStationaryJitter() {
        val sightings = listOf(
            ping("s1", 0.0, baseTimeMs - 1_200_000L),
            ping("s2", 18.0, baseTimeMs - 600_000L),
            ping("s3", 5.0, baseTimeMs - 300_000L),
            ping("s4", 22.0, baseTimeMs - 60_000L),
        )
        assertNull(
            MovementDetector.detect(
                device = device(),
                observations = sightings,
                sensitivity = MovementSensitivity.SENSITIVE,
                nowMs = baseTimeMs,
            ),
        )
    }

    @Test
    fun suppressesMovementWithinAccuracyRadius() {
        val sightings = listOf(
            ping("s1", 0.0, baseTimeMs - 900_000L, accuracy = 200.0),
            ping("s2", 150.0, baseTimeMs - 450_000L, accuracy = 200.0),
            ping("s3", 300.0, baseTimeMs - 60_000L, accuracy = 200.0),
        )
        // Steps are ~150m each (< 200m accuracy radius), so both step and jump are suppressed.
        assertNull(
            MovementDetector.detect(
                device = device(),
                observations = sightings,
                sensitivity = MovementSensitivity.BALANCED,
                nowMs = baseTimeMs,
            ),
        )
    }

    @Test
    fun respectsCooldownAndDuplicateSighting() {
        val sightings = listOf(
            ping("s1", 0.0, baseTimeMs - 600_000L),
            ping("s2", 400.0, baseTimeMs - 60_000L),
        )
        // Duplicate latest sighting ID -> suppressed even if cooldown elapsed.
        assertNull(
            MovementDetector.detect(
                device = device(),
                observations = sightings,
                sensitivity = MovementSensitivity.BALANCED,
                lastNotifiedSightingId = "s2",
                lastNotifiedAtMs = baseTimeMs - 3_600_000L,
                nowMs = baseTimeMs,
            ),
        )

        // Cooldown active -> suppressed even for a new sighting.
        assertNull(
            MovementDetector.detect(
                device = device(),
                observations = sightings,
                sensitivity = MovementSensitivity.BALANCED,
                lastNotifiedSightingId = "s1",
                lastNotifiedAtMs = baseTimeMs - MovementSensitivity.BALANCED.cooldownMs + 1_000L,
                nowMs = baseTimeMs,
            ),
        )

        // Stationary sighting arriving after cooldown for already-notified jump -> suppressed.
        val afterStationary = sightings + ping("s3", 410.0, baseTimeMs - 10_000L)
        assertNull(
            MovementDetector.detect(
                device = device(),
                observations = afterStationary,
                sensitivity = MovementSensitivity.BALANCED,
                lastNotifiedSightingId = "s2",
                lastNotifiedAtMs = baseTimeMs - MovementSensitivity.BALANCED.cooldownMs - 1_000L,
                nowMs = baseTimeMs,
            ),
        )

        // New movement after cooldown -> triggers.
        val afterNewMove = sightings + ping("s3", 820.0, baseTimeMs - 10_000L)
        val alert = MovementDetector.detect(
            device = device(),
            observations = afterNewMove,
            sensitivity = MovementSensitivity.BALANCED,
            lastNotifiedSightingId = "s2",
            lastNotifiedAtMs = baseTimeMs - MovementSensitivity.BALANCED.cooldownMs - 1_000L,
            nowMs = baseTimeMs,
        )
        assertNotNull(alert)
        assertEquals("s3", alert!!.triggerSightingId)
    }

    @Test
    fun returnsNullWhenTrackingDisabled() {
        val sightings = listOf(
            ping("s1", 0.0, baseTimeMs - 600_000L),
            ping("s2", 1_000.0, baseTimeMs - 60_000L),
        )
        assertNull(
            MovementDetector.detect(
                device = device(trackingEnabled = false),
                observations = sightings,
                sensitivity = MovementSensitivity.SENSITIVE,
                nowMs = baseTimeMs,
            ),
        )
    }

    @Test
    fun respectsSensitivityThresholds() {
        // Two 75m steps: triggers SENSITIVE (60m) but NOT BALANCED (100m) or LARGE (250m).
        val smallMoves = listOf(
            ping("s1", 0.0, baseTimeMs - 1_200_000L),
            ping("s2", 75.0, baseTimeMs - 600_000L),
            ping("s3", 150.0, baseTimeMs - 60_000L),
        )
        assertNotNull(MovementDetector.detect(device(), smallMoves, MovementSensitivity.SENSITIVE, nowMs = baseTimeMs))
        assertNull(MovementDetector.detect(device(), smallMoves, MovementSensitivity.BALANCED, nowMs = baseTimeMs))
        assertNull(MovementDetector.detect(device(), smallMoves, MovementSensitivity.LARGE, nowMs = baseTimeMs))

        // Single 500m jump: triggers SENSITIVE (150m) and BALANCED (300m) but NOT LARGE (750m).
        val midJump = listOf(
            ping("j1", 0.0, baseTimeMs - 600_000L),
            ping("j2", 500.0, baseTimeMs - 60_000L),
        )
        assertNotNull(MovementDetector.detect(device(), midJump, MovementSensitivity.SENSITIVE, nowMs = baseTimeMs))
        assertNotNull(MovementDetector.detect(device(), midJump, MovementSensitivity.BALANCED, nowMs = baseTimeMs))
        assertNull(MovementDetector.detect(device(), midJump, MovementSensitivity.LARGE, nowMs = baseTimeMs))

        // Single 800m jump: triggers LARGE (750m).
        val largeJump = listOf(
            ping("l1", 0.0, baseTimeMs - 600_000L),
            ping("l2", 800.0, baseTimeMs - 60_000L),
        )
        assertNotNull(MovementDetector.detect(device(), largeJump, MovementSensitivity.LARGE, nowMs = baseTimeMs))
    }
}
