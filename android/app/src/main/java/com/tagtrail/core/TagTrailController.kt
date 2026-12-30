package com.tagtrail.core

import kotlinx.coroutines.flow.StateFlow

interface TagTrailController {
    val uiState: StateFlow<TagTrailUiState>
    fun enterDemo()
    fun exitDemo()
    suspend fun fetchUnlockUrl(): Result<String>
    fun completeGoogleWebSignIn(auth: WebAuthPayload)
    fun importSecretsJson(jsonContent: String)
    fun reconnectGoogle()
    fun disconnectGoogle()
    fun cancelActiveOperation()
    fun selectDevice(deviceId: String)
    fun selectDeviceAndPoll(deviceId: String)
    fun refreshDevices()
    fun setDeviceTracking(deviceId: String, enabled: Boolean)
    fun locateNow()
    fun startSound(deviceId: String? = null)
    fun stopSound(deviceId: String? = null)
    fun selectSighting(sightingId: String?)
    fun setHistoryWindow(window: HistoryWindow)
    fun setSearchQuery(query: String)
    fun setSimplifiedDisplay(enabled: Boolean)
    fun setPollIntervalMinutes(minutes: Int)
    fun setRetentionDays(days: Int)
    fun setMapStyle(style: MapStyleOption)
    fun setMovementAlertsEnabled(enabled: Boolean)
    fun setMovementSensitivity(sensitivity: MovementSensitivity)
    fun saveSemanticPlace(deviceId: String?, label: String, latitude: Double, longitude: Double)
    fun deleteSemanticPlace(placeId: String)
    fun deleteSelectedDeviceHistory()
    suspend fun buildCsvForSelectedDevice(): Result<Pair<String, String>>
    fun dismissStatus()
    fun notifyStatus(message: String, isError: Boolean = false)
}
