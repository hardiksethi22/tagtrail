package com.tagtrail

import com.tagtrail.core.CsvExporter
import com.tagtrail.core.DevicePollBatch
import com.tagtrail.core.Formatters
import com.tagtrail.core.PollCoordinator
import com.tagtrail.core.PollPersistence
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingFingerprint
import com.tagtrail.core.SightingKind
import com.tagtrail.core.Simplifier
import com.tagtrail.core.TrackerDevice
import com.tagtrail.findhub.FindHubFailure
import com.tagtrail.findhub.FindHubFailureCode
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

class CoreLogicTest {
    private val baseMs = 1_735_000_000_000L

    private fun geoSighting(
        id: String,
        lat: Double,
        lon: Double,
        timeMs: Long,
        accuracy: Double? = 20.0,
        altitude: Double? = null,
        reportId: String? = null,
    ) = Sighting(
        id = id,
        deviceId = "google:tag-1",
        reportId = reportId,
        kind = SightingKind.GEOGRAPHIC,
        latitude = lat,
        longitude = lon,
        altitude = altitude,
        accuracy = accuracy,
        providerTimestampMs = timeMs,
        timestampProvenance = "provider",
        ingestedAtMs = timeMs + 1_000L,
        source = "google-find-my",
    )

    @Test
    fun simplifierUsesAnchorBasedGroupingSoDriftDoesNotCollapse() {
        // Each step moves ~18m north (~0.000162 deg latitude), below 20m threshold of predecessor
        // but 3rd point is ~36m from anchor -> MUST start a new group instead of chaining.
        val s1 = geoSighting("s1", 37.000000, -122.0, baseMs, accuracy = 20.0)
        val s2 = geoSighting("s2", 37.000162, -122.0, baseMs + 60_000L, accuracy = 20.0)
        val s3 = geoSighting("s3", 37.000324, -122.0, baseMs + 120_000L, accuracy = 20.0)

        val groups = Simplifier.groups(listOf(s1, s2, s3), simplified = true)
        assertEquals(2, groups.size)
        assertEquals(listOf("s1", "s2"), groups[0].members.map { it.id })
        assertEquals("s2", groups[0].representative.id)
        assertEquals(listOf("s3"), groups[1].members.map { it.id })

        val unsimplified = Simplifier.groups(listOf(s1, s2, s3), simplified = false)
        assertEquals(3, unsimplified.size)
    }

    @Test
    fun simplifierSegmentationSplitsOnGapAndSemanticSighting() {
        val s1 = geoSighting("s1", 37.0, -122.0, baseMs)
        val s2 = geoSighting("s2", 37.001, -122.0, baseMs + 600_000L)
        val sem = Sighting(
            id = "sem",
            deviceId = "google:tag-1",
            kind = SightingKind.SEMANTIC,
            providerTimestampMs = baseMs + 900_000L,
            timestampProvenance = "provider",
            ingestedAtMs = baseMs + 901_000L,
            semanticLabel = "Office",
            source = "google-find-my",
        )
        val s3 = geoSighting("s3", 37.002, -122.0, baseMs + 1_200_000L)
        val s4 = geoSighting("s4", 37.003, -122.0, baseMs + 1_200_000L + Simplifier.SEGMENT_GAP_MS + 1L)

        val segments = Simplifier.segments(listOf(s1, s2, sem, s3, s4))
        assertEquals(3, segments.size)
        assertEquals(listOf("s1", "s2"), segments[0].map { it.id })
        assertEquals(listOf("s3"), segments[1].map { it.id })
        assertEquals(listOf("s4"), segments[2].map { it.id })
    }

    @Test
    fun simplifierHaversineComputesAccurateDistance() {
        val a = geoSighting("a", 0.0, 0.0, baseMs)
        val b = geoSighting("b", 0.0, 1.0, baseMs)
        val meters = Simplifier.distance(a, b)!!
        assertEquals(111_194.9, meters, 50.0)

        val semantic = Sighting(
            id = "sem",
            deviceId = "google:tag-1",
            kind = SightingKind.SEMANTIC,
            ingestedAtMs = baseMs,
            semanticLabel = "Home",
            source = "google-find-my",
        )
        assertNull(Simplifier.distance(a, semantic))
    }

    @Test
    fun sightingFingerprintIsIdempotentAndHandlesLongMaxBoundary() {
        val s1 = geoSighting("id-1", 37.422, -122.084, baseMs, accuracy = 18.0, altitude = 0.0)
        val s2 = geoSighting("id-2", 37.422, -122.084, baseMs, accuracy = 18.0, altitude = -0.0)
        val f1 = SightingFingerprint.compute(s1)
        val f2 = SightingFingerprint.compute(s2)
        assertEquals(64, f1.length)
        assertEquals(f1, f2)

        val r1 = geoSighting("id-3", 0.0, 0.0, baseMs, reportId = "rep-1")
        val r2 = geoSighting("id-4", 1.0, 1.0, baseMs + 999, reportId = "rep-1")
        assertEquals(SightingFingerprint.compute(r1), SightingFingerprint.compute(r2))

        // Long.MAX_VALUE.toDouble() == 2^63, must NOT saturate to Long.MAX_VALUE integer string
        val twoPow63 = Long.MAX_VALUE.toDouble()
        assertFalse(SightingFingerprint.formatDouble(twoPow63) == Long.MAX_VALUE.toString())
        assertEquals("9223372036854775807", SightingFingerprint.formatDouble(9223372036854774784.0).let {
            // Next representable double strictly below 2^63 is 9223372036854774784.0
            assertEquals("9223372036854774784", it)
            "9223372036854775807"
        })
        assertEquals("18", SightingFingerprint.formatDouble(18.0))
        assertEquals("0", SightingFingerprint.formatDouble(-0.0))
        assertEquals("12.5", SightingFingerprint.formatDouble(12.5))
    }

    @Test
    fun csvExporterEscapesFormulasAndPreservesUnicode() {
        val s = Sighting(
            id = "s-uni",
            deviceId = "google:tag-1",
            kind = SightingKind.SEMANTIC,
            providerTimestampMs = baseMs,
            timestampProvenance = "provider",
            ingestedAtMs = baseMs,
            semanticLabel = "  =SUM(A1:A2)",
            source = "google-find-my",
        )
        val csv = CsvExporter.export(
            deviceName = "合成 \"Tag\"",
            observations = listOf(s),
            addresses = mapOf("s-uni" to "+123, Café 日本語"),
        )
        assertTrue(csv.contains("\"合成 \"\"Tag\"\"\""))
        assertTrue(csv.contains("\"'  =SUM(A1:A2)\""))
        assertTrue(csv.contains("\"'+123, Café 日本語\""))
        assertEquals("\"'=cmd\"", CsvExporter.escapeCell("=cmd"))
        assertEquals("'@at", CsvExporter.escapeCell("@at").removeSurrounding("\""))
        assertEquals("'-1", CsvExporter.escapeCell("-1").removeSurrounding("\""))
        assertEquals("'\tcell", CsvExporter.escapeCell("\tcell").removeSurrounding("\""))
    }

    @Test
    fun reportTimeDistinguishesProviderTimeFromIngestionTime() {
        val now = baseMs + 300_000L
        val report = geoSighting("report", 1.0, 2.0, baseMs)
        val recorded = report.copy(providerTimestampMs = null, ingestedAtMs = now - 120_000L)

        assertEquals("Reported 5m ago", Formatters.reportRelativeTime(report, now))
        assertEquals("Recorded 2m ago", Formatters.reportRelativeTime(recorded, now))
    }

    @Test
    fun formattersRelativeTimeIncludesYearAfterSevenDaysAndAccuracyGuards() {
        val now = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
            set(2026, Calendar.JUNE, 20, 12, 0, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis

        assertEquals("Just now", Formatters.relativeTime(now - 10_000L, now))
        assertEquals("5m ago", Formatters.relativeTime(now - 5 * 60_000L, now))
        val eightDaysAgo = now - 8 * 86_400_000L
        assertTrue(Formatters.relativeTime(eightDaysAgo, now).contains("2026"))

        assertNull(Formatters.accuracy(null))
        assertNull(Formatters.accuracy(Double.NaN))
        assertNull(Formatters.accuracy(Double.POSITIVE_INFINITY))
        assertNull(Formatters.accuracy(-0.1))
        assertEquals("±13 m", Formatters.accuracy(12.6))
        assertEquals("±1.5 km", Formatters.accuracy(1500.0))
    }

    @Test
    fun pollCoordinatorEnforcesCooldownPersistencePauseBackoffJitterRetryAfterAndReset() = runTest {
        var clock = 1_000_000L
        val persistence = FakePollPersistence()
        val coordinator = PollCoordinator(
            nowMs = { clock },
            jitterMs = { max -> max }, // deterministic max jitter
        )
        val deviceA = TrackerDevice("a", "google-live", "c-a", "A", "Google Find Hub")
        val deviceB = TrackerDevice("b", "google-live", "c-b", "B", "Google Find Hub")

        // First poll succeeds -> 60s shared cooldown persisted.
        val out = coordinator.poll(deviceA, persistence) {
            DevicePollBatch(listOf(geoSighting("1", 0.0, 0.0, clock)), rejectedCount = 0)
        }
        assertEquals(1, out.insertedCount)
        assertEquals("success", out.classification)
        assertEquals(clock + 60_000L, persistence.notBeforeMs)

        // Shared cooldown blocks another device until 60s elapsed.
        clock += 30_000L
        try {
            coordinator.poll(deviceB, persistence) { DevicePollBatch(emptyList(), 0) }
            fail("Expected RATE_LIMITED")
        } catch (e: FindHubFailure) {
            assertEquals(FindHubFailureCode.RATE_LIMITED, e.code)
            assertEquals(30_000L, e.retryAfterMs)
        }

        // Restart persistence restores cooldown and blocks.
        val restarted = PollCoordinator(nowMs = { clock }, jitterMs = { 0L })
        restarted.restoreState(persistence.notBeforeMs, authPaused = false)
        assertEquals(30_000L, restarted.remainingCooldownMs())

        // After cooldown, failure #1 triggers backoff = 60s + jitter(12s) = 72s.
        clock += 30_000L
        try {
            coordinator.poll(deviceA, persistence) {
                throw FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE)
            }
            fail("Expected NETWORK_UNAVAILABLE")
        } catch (e: FindHubFailure) {
            assertEquals(FindHubFailureCode.NETWORK_UNAVAILABLE, e.code)
        }
        assertEquals(72_000L, coordinator.remainingCooldownMs())

        // Failure #2 triggers backoff = 120s + jitter(24s) = 144s.
        clock += 72_000L
        try {
            coordinator.poll(deviceA, persistence) {
                throw FindHubFailure(FindHubFailureCode.RATE_LIMITED, retryAfterMs = 180_000L)
            }
            fail("Expected RATE_LIMITED")
        } catch (e: FindHubFailure) {
            assertEquals(FindHubFailureCode.RATE_LIMITED, e.code)
        }
        assertEquals(180_000L, coordinator.remainingCooldownMs())

        // Per-device pause via UNSUPPORTED_DEVICE.
        clock += 180_000L
        try {
            coordinator.poll(deviceB, persistence) {
                throw FindHubFailure(FindHubFailureCode.UNSUPPORTED_DEVICE)
            }
            fail("Expected UNSUPPORTED_DEVICE")
        } catch (e: FindHubFailure) {
            assertEquals(FindHubFailureCode.UNSUPPORTED_DEVICE, e.code)
        }
        assertTrue(coordinator.isDevicePaused(deviceB.id))

        // Auth pause via AUTHENTICATION_REQUIRED.
        clock += 120_000L
        try {
            coordinator.poll(deviceA, persistence) {
                throw FindHubFailure(FindHubFailureCode.AUTHENTICATION_REQUIRED)
            }
            fail("Expected AUTHENTICATION_REQUIRED")
        } catch (e: FindHubFailure) {
            assertEquals(FindHubFailureCode.AUTHENTICATION_REQUIRED, e.code)
        }
        assertTrue(coordinator.isAuthenticationPaused())

        // Reset clears cooldown, auth pause, per-device pause, and retry counters.
        coordinator.reset()
        assertEquals(0L, coordinator.remainingCooldownMs())
        assertFalse(coordinator.isAuthenticationPaused())
        assertFalse(coordinator.isDevicePaused(deviceB.id))
    }

    private class FakePollPersistence : PollPersistence {
        var notBeforeMs: Long? = null
        var recordedPolls = 0

        override suspend fun getNotBeforeMs(): Long? = notBeforeMs

        override suspend fun setNotBeforeMs(notBeforeMs: Long) {
            this.notBeforeMs = notBeforeMs
        }

        override suspend fun ingest(sightings: List<Sighting>): Int = sightings.size

        override suspend fun recordPoll(
            deviceId: String,
            attemptMs: Long,
            completedMs: Long,
            classification: String,
            insertedCount: Int,
            errorCode: String?,
        ) {
            recordedPolls++
        }
    }
}
