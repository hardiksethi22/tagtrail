package com.tagtrail.core

import java.util.UUID

enum class SightingKind(val rawValue: String) {
    GEOGRAPHIC("geographic"),
    SEMANTIC("semantic");

    companion object {
        fun fromRaw(value: String): SightingKind = when (value) {
            "geographic" -> GEOGRAPHIC
            "semantic" -> SEMANTIC
            else -> throw IllegalArgumentException("Unknown sighting kind: $value")
        }
    }
}

enum class HistoryWindow(val label: String, val durationMs: Long?) {
    ONE_HOUR("1h", 3_600_000L),
    TWENTY_FOUR_HOURS("24h", 86_400_000L),
    SEVEN_DAYS("7d", 7 * 86_400_000L),
    ALL("All", null),
}

enum class ConnectionState {
    LOADING,
    DISCONNECTED,
    READY,
    POLLING,
    AUTHENTICATION_REQUIRED,
    CREDENTIALS_LOCKED,
    RATE_LIMITED,
    OFFLINE,
    ERROR,
}

enum class MapStyleOption(val label: String) {
    AUTO("Auto"),
    LIGHT("Light"),
    DARK("Dark"),
}

data class TrackerDevice(
    val id: String,
    val profileId: String,
    val canonicId: String,
    val name: String,
    val network: String,
    val trackingEnabled: Boolean = false,
    val lastAttemptMs: Long? = null,
    val lastSuccessMs: Long? = null,
    val lastIngestionMs: Long? = null,
)

data class Sighting(
    val id: String = UUID.randomUUID().toString(),
    val deviceId: String,
    val reportId: String? = null,
    val kind: SightingKind,
    val latitude: Double? = null,
    val longitude: Double? = null,
    val altitude: Double? = null,
    val accuracy: Double? = null,
    val providerTimestampMs: Long? = null,
    val timestampProvenance: String = "unavailable",
    val ingestedAtMs: Long,
    val semanticLabel: String? = null,
    val source: String,
) {
    val effectiveTimeMs: Long get() = providerTimestampMs ?: ingestedAtMs

    fun validate() {
        require(deviceId.isNotEmpty() && source.isNotEmpty() && timestampProvenance.isNotEmpty()) {
            "Invalid sighting metadata"
        }
        if (reportId != null) {
            require(reportId.isNotEmpty()) { "reportId must not be empty" }
        }
        if (latitude != null && longitude != null) {
            require(
                latitude.isFinite() &&
                    longitude.isFinite() &&
                    latitude in -90.0..90.0 &&
                    longitude in -180.0..180.0,
            ) { "Invalid coordinates" }
        } else {
            require(latitude == null && longitude == null && kind != SightingKind.GEOGRAPHIC) {
                "Geographic sightings require both latitude and longitude"
            }
        }
        if (accuracy != null) {
            require(accuracy.isFinite() && accuracy >= 0.0) { "Invalid accuracy" }
        }
        if (altitude != null) {
            require(altitude.isFinite()) { "Invalid altitude" }
        }
        if (providerTimestampMs != null) {
            require(providerTimestampMs >= 0L) { "Invalid providerTimestampMs" }
        }
        require(ingestedAtMs >= 0L) { "Invalid ingestedAtMs" }
    }
}

data class SightingGroup(
    val id: String,
    val representative: Sighting,
    val members: List<Sighting>,
    val startTimeMs: Long,
    val endTimeMs: Long,
)

data class SemanticPlace(
    val id: String,
    val profileId: String,
    val deviceId: String?,
    val label: String,
    val latitude: Double,
    val longitude: Double,
)

data class WebAuthPayload(
    val oauthToken: String,
    val vaultKeys: String,
    val username: String = "",
)

data class StatusNotice(
    val id: Long,
    val message: String,
    val isError: Boolean,
    val needsReconnect: Boolean = false,
)

data class TagTrailUiState(
    val onboardingComplete: Boolean = false,
    val isDemoMode: Boolean = false,
    val isBusy: Boolean = false,
    val pollStageMessage: String? = null,
    val connectionState: ConnectionState = ConnectionState.LOADING,
    val accountEmail: String? = null,
    val devices: List<TrackerDevice> = emptyList(),
    val selectedDeviceId: String? = null,
    val deviceLatestSightings: Map<String, Sighting> = emptyMap(),
    val observations: List<Sighting> = emptyList(),
    val latestObservation: Sighting? = null,
    val groups: List<SightingGroup> = emptyList(),
    val filteredGroups: List<SightingGroup> = emptyList(),
    val trailSegments: List<List<Sighting>> = emptyList(),
    val selectedSightingId: String? = null,
    val semanticPlaces: List<SemanticPlace> = emptyList(),
    val historyWindow: HistoryWindow = HistoryWindow.TWENTY_FOUR_HOURS,
    val searchQuery: String = "",
    val simplifiedDisplay: Boolean = true,
    val pollIntervalMinutes: Int = 15,
    val retentionDays: Int = 90,
    val cooldownRemainingSeconds: Int = 0,
    val mapStyle: MapStyleOption = MapStyleOption.AUTO,
    val statusNotice: StatusNotice? = null,
    val trimmedMapPointCount: Int = 0,
    val ringingDeviceId: String? = null,
    val soundBusyDeviceId: String? = null,
    val movementAlertsEnabled: Boolean = false,
    val movementSensitivity: MovementSensitivity = MovementSensitivity.BALANCED,
) {
    val selectedDevice: TrackerDevice?
        get() = selectedDeviceId?.let { id -> devices.firstOrNull { it.id == id } }

    val selectedSighting: Sighting?
        get() {
            val id = selectedSightingId ?: return null
            return observations.firstOrNull { it.id == id }
        }

    val canPollNow: Boolean
        get() = !isBusy &&
            selectedDeviceId != null &&
            cooldownRemainingSeconds <= 0 &&
            connectionState != ConnectionState.LOADING &&
            connectionState != ConnectionState.DISCONNECTED &&
            connectionState != ConnectionState.AUTHENTICATION_REQUIRED &&
            connectionState != ConnectionState.CREDENTIALS_LOCKED &&
            connectionState != ConnectionState.POLLING
}
