package com.tagtrail.data

import com.tagtrail.core.DevicePollBatch
import com.tagtrail.core.SemanticPlace
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingKind
import com.tagtrail.core.TrackerDevice

/**
 * Provides realistic synthetic trackers and multi-day SF Bay Area trails for Demo mode.
 */
object DemoProvider {
    const val PROFILE_ID = "demo"
    private const val SOURCE = "demo fixture"
    private const val PROVENANCE = "synthetic fixture"
    private const val HOUR_MS = 3_600_000L
    private const val MINUTE_MS = 60_000L
    private const val DAY_MS = 86_400_000L

    private data class Waypoint(
        val offsetMs: Long,
        val lat: Double,
        val lon: Double,
        val accuracy: Double,
        val label: String?,
        val altitude: Double? = null,
    )

    fun devices(): List<TrackerDevice> = listOf(
        TrackerDevice(
            id = "demo:demo-keyring",
            profileId = PROFILE_ID,
            canonicId = "demo-keyring",
            name = "Demo Keyring",
            network = "Google Find Hub",
            trackingEnabled = true,
        ),
        TrackerDevice(
            id = "demo:demo-backpack",
            profileId = PROFILE_ID,
            canonicId = "demo-backpack",
            name = "Demo Backpack",
            network = "Google Find Hub",
            trackingEnabled = false,
        ),
        TrackerDevice(
            id = "demo:demo-bike",
            profileId = PROFILE_ID,
            canonicId = "demo-bike",
            name = "Demo Bike",
            network = "Google Find Hub",
            trackingEnabled = false,
        ),
    )

    fun seedPlaces(): List<SemanticPlace> = listOf(
        SemanticPlace(
            id = "demo-place-home",
            profileId = PROFILE_ID,
            deviceId = null,
            label = "Home",
            latitude = 37.7694,
            longitude = -122.4862,
        ),
        SemanticPlace(
            id = "demo-place-studio",
            profileId = PROFILE_ID,
            deviceId = "demo:demo-backpack",
            label = "Downtown Studio",
            latitude = 37.7749,
            longitude = -122.4194,
        ),
    )

    suspend fun seedIfEmpty(store: TagTrailStore, nowMs: Long = System.currentTimeMillis()) {
        val list = devices()
        store.upsertDevices(list)
        if (store.semanticPlaces(PROFILE_ID, null).isEmpty()) {
            for (place in seedPlaces()) {
                store.saveSemanticPlace(place)
            }
        }
        val existingKeyring = store.observations("demo:demo-keyring", limit = 1)
        if (existingKeyring.isNotEmpty()) return
        val hourBucket = nowMs / HOUR_MS
        val baseTime = hourBucket * HOUR_MS
        val rows = buildList {
            for (device in list) {
                addAll(historicalTrailFor(device, baseTime, nowMs))
            }
        }
        store.ingest(rows)
    }

    fun startSound(deviceId: String): Boolean = true

    fun stopSound(deviceId: String): Boolean = true

    fun poll(device: TrackerDevice, nowMs: Long = System.currentTimeMillis()): DevicePollBatch {
        val generation = nowMs / HOUR_MS
        val baseTime = generation * HOUR_MS
        val waypoints = when (device.canonicId) {
            "demo-backpack" -> listOf(
                Waypoint(22 * MINUTE_MS, 37.7749, -122.4194, 16.0, "Market Street", 14.0),
                Waypoint(11 * MINUTE_MS, 37.7761, -122.4172, 18.0, "Yerba Buena Gardens", 12.0),
                Waypoint(3 * MINUTE_MS, 37.7786, -122.4148, 12.0, "Salesforce Park", 21.0),
            )
            "demo-bike" -> listOf(
                Waypoint(28 * MINUTE_MS, 37.7690, -122.4660, 24.0, "Golden Gate Park", 72.0),
                Waypoint(14 * MINUTE_MS, 37.7715, -122.4545, 19.0, "Panhandle Path", 68.0),
                Waypoint(4 * MINUTE_MS, 37.7755, -122.4382, 15.0, "Alamo Square", 85.0),
            )
            else -> listOf(
                Waypoint(33 * MINUTE_MS, 37.7694, -122.4862, 14.0, "Lands End", 44.0),
                Waypoint(22 * MINUTE_MS, 37.7699, -122.4828, 18.0, "Sutro Baths", 22.0),
                Waypoint(11 * MINUTE_MS, 37.7712, -122.4781, 16.0, "Ocean Beach Trail", 18.0),
            )
        }
        val sightings = waypoints.mapIndexed { idx, wp ->
            Sighting(
                id = "demo-${device.canonicId}-poll-$idx-$generation",
                deviceId = device.id,
                reportId = "demo-poll-${device.canonicId}-$idx-$generation",
                kind = SightingKind.GEOGRAPHIC,
                latitude = wp.lat,
                longitude = wp.lon,
                altitude = wp.altitude,
                accuracy = wp.accuracy,
                providerTimestampMs = baseTime - wp.offsetMs,
                timestampProvenance = PROVENANCE,
                ingestedAtMs = nowMs,
                semanticLabel = wp.label,
                source = SOURCE,
            )
        }
        return DevicePollBatch(sightings, rejectedCount = 0)
    }

    private fun historicalTrailFor(
        device: TrackerDevice,
        baseTime: Long,
        nowMs: Long,
    ): List<Sighting> {
        val waypoints = when (device.canonicId) {
            "demo-backpack" -> listOf(
                Waypoint(3 * DAY_MS + 4 * HOUR_MS, 37.7955, -122.3937, 22.0, "Ferry Building", 5.0),
                Waypoint(3 * DAY_MS + 2 * HOUR_MS, 37.7897, -122.4014, 19.0, "Montgomery Station", 12.0),
                Waypoint(2 * DAY_MS + 5 * HOUR_MS, 37.7749, -122.4194, 15.0, "Downtown Studio", 16.0),
                Waypoint(1 * DAY_MS + 6 * HOUR_MS, 37.7748, -122.4192, 18.0, "Downtown Studio", 16.0),
                Waypoint(14 * HOUR_MS, 37.7852, -122.4090, 21.0, "Union Square", 19.0),
                Waypoint(5 * HOUR_MS, 37.7764, -122.4170, 14.0, "Yerba Buena Gardens", 13.0),
                Waypoint(40 * MINUTE_MS, 37.7749, -122.4194, 16.0, "Market Street", 14.0),
            )
            "demo-bike" -> listOf(
                Waypoint(4 * DAY_MS + 3 * HOUR_MS, 37.8087, -122.4098, 25.0, "Embarcadero Pier", 4.0),
                Waypoint(2 * DAY_MS + 7 * HOUR_MS, 37.8024, -122.4486, 20.0, "Crissy Field", 6.0),
                Waypoint(1 * DAY_MS + 3 * HOUR_MS, 37.7793, -122.4631, 18.0, "Clement Street", 58.0),
                Waypoint(9 * HOUR_MS, 37.7690, -122.4660, 20.0, "Golden Gate Park", 72.0),
                Waypoint(2 * HOUR_MS, 37.7715, -122.4545, 17.0, "Panhandle Path", 68.0),
                Waypoint(25 * MINUTE_MS, 37.7755, -122.4382, 14.0, "Alamo Square", 85.0),
            )
            else -> listOf(
                Waypoint(3 * DAY_MS + 6 * HOUR_MS, 37.7694, -122.4862, 16.0, "Home", 44.0),
                Waypoint(3 * DAY_MS + 5 * HOUR_MS, 37.7695, -122.4861, 14.0, "Home", 44.0),
                Waypoint(2 * DAY_MS + 8 * HOUR_MS, 37.7651, -122.4694, 22.0, "Inner Sunset Coffee", 51.0),
                Waypoint(2 * DAY_MS + 4 * HOUR_MS, 37.7694, -122.4862, 15.0, "Home", 44.0),
                Waypoint(1 * DAY_MS + 7 * HOUR_MS, 37.7812, -122.4956, 26.0, "Cliff House Overlook", 38.0),
                Waypoint(18 * HOUR_MS, 37.7785, -122.4898, 20.0, "Sutro Heights Park", 62.0),
                Waypoint(6 * HOUR_MS, 37.7694, -122.4862, 14.0, "Home", 44.0),
                Waypoint(3 * HOUR_MS, 37.7699, -122.4828, 17.0, "Sutro Baths", 22.0),
                Waypoint(20 * MINUTE_MS, 37.7712, -122.4781, 15.0, "Ocean Beach Trail", 18.0),
            )
        }
        return waypoints.mapIndexed { idx, wp ->
            Sighting(
                id = "demo-${device.canonicId}-seed-$idx",
                deviceId = device.id,
                reportId = "demo-seed-${device.canonicId}-$idx",
                kind = SightingKind.GEOGRAPHIC,
                latitude = wp.lat,
                longitude = wp.lon,
                altitude = wp.altitude,
                accuracy = wp.accuracy,
                providerTimestampMs = baseTime - wp.offsetMs,
                timestampProvenance = PROVENANCE,
                ingestedAtMs = nowMs,
                semanticLabel = wp.label,
                source = SOURCE,
            )
        }
    }
}
