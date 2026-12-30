package com.tagtrail.core

import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

object Simplifier {
    private const val EARTH_RADIUS_METERS = 6_371_000.0
    const val GROUP_WINDOW_MS = 1_800_000L
    const val SEGMENT_GAP_MS = 3_600_000L

    fun distance(a: Sighting, b: Sighting): Double? {
        val lat1 = a.latitude ?: return null
        val lon1 = a.longitude ?: return null
        val lat2 = b.latitude ?: return null
        val lon2 = b.longitude ?: return null
        val p = Math.PI / 180.0
        val dLat = (lat2 - lat1) * p
        val dLon = (lon2 - lon1) * p
        val h = sin(dLat / 2.0).pow(2) +
            cos(lat1 * p) * cos(lat2 * p) * sin(dLon / 2.0).pow(2)
        val clamped = min(1.0, max(0.0, h))
        return EARTH_RADIUS_METERS * 2.0 * atan2(sqrt(clamped), sqrt(max(0.0, 1.0 - clamped)))
    }

    fun groups(observations: List<Sighting>, simplified: Boolean): List<SightingGroup> {
        val sorted = observations.sortedWith(compareBy<Sighting> { it.effectiveTimeMs }.thenBy { it.id })
        val result = mutableListOf<SightingGroup>()
        var anchor: Sighting? = null

        for (row in sorted) {
            var grouped = false
            val groupAnchor = anchor
            if (
                simplified &&
                groupAnchor != null &&
                groupAnchor.kind == SightingKind.GEOGRAPHIC &&
                row.kind == SightingKind.GEOGRAPHIC &&
                groupAnchor.accuracy != null &&
                row.accuracy != null &&
                row.effectiveTimeMs - groupAnchor.effectiveTimeMs <= GROUP_WINDOW_MS
            ) {
                val meters = distance(groupAnchor, row)
                val threshold = max(10.0, min(50.0, max(groupAnchor.accuracy, row.accuracy)))
                if (meters != null && meters <= threshold && result.isNotEmpty()) {
                    val last = result.last()
                    result[result.lastIndex] = SightingGroup(
                        id = row.id,
                        representative = row,
                        members = last.members + row,
                        startTimeMs = last.startTimeMs,
                        endTimeMs = row.effectiveTimeMs,
                    )
                    grouped = true
                }
            }
            if (!grouped) {
                result.add(
                    SightingGroup(
                        id = row.id,
                        representative = row,
                        members = listOf(row),
                        startTimeMs = row.effectiveTimeMs,
                        endTimeMs = row.effectiveTimeMs,
                    ),
                )
                anchor = row
            }
        }
        return result
    }

    fun segments(observations: List<Sighting>): List<List<Sighting>> {
        val sorted = observations.sortedWith(compareBy<Sighting> { it.effectiveTimeMs }.thenBy { it.id })
        val result = mutableListOf<List<Sighting>>()
        var segment = mutableListOf<Sighting>()

        for (row in sorted) {
            if (row.kind != SightingKind.GEOGRAPHIC) {
                if (segment.isNotEmpty()) {
                    result.add(segment)
                    segment = mutableListOf()
                }
                continue
            }
            val last = segment.lastOrNull()
            if (last != null && row.effectiveTimeMs - last.effectiveTimeMs > SEGMENT_GAP_MS) {
                result.add(segment)
                segment = mutableListOf()
            }
            segment.add(row)
        }
        if (segment.isNotEmpty()) {
            result.add(segment)
        }
        return result
    }
}
