package com.tagtrail.data

import android.content.Context
import com.tagtrail.core.ConnectionState
import com.tagtrail.core.CsvExporter
import com.tagtrail.core.Formatters
import com.tagtrail.core.HistoryWindow
import com.tagtrail.core.MapStyleOption
import com.tagtrail.core.MovementDetector
import com.tagtrail.core.MovementSensitivity
import com.tagtrail.core.PollCoordinator
import com.tagtrail.core.PollPersistence
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingGroup
import com.tagtrail.core.Simplifier
import com.tagtrail.core.StatusNotice
import com.tagtrail.core.TagTrailController
import com.tagtrail.core.TagTrailUiState
import com.tagtrail.core.TrackerDevice
import com.tagtrail.core.WebAuthPayload
import com.tagtrail.findhub.FindHubClient
import com.tagtrail.findhub.FindHubFailure
import com.tagtrail.findhub.FindHubFailureCode
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.ceil

/**
 * Full [TagTrailController] implementation backed by isolated `demo.db` / `live.db`
 * Room databases, Android Keystore AES-256-GCM credentials, pure-Kotlin [FindHubClient],
 * [PollCoordinator], [ConnectivityMonitor], [GeocodingService], and [PollWorker].
 */
class TagTrailRepository(
    context: Context,
) : TagTrailController {
    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val credentialStore = EncryptedCredentialStore(appContext)
    private val findHubClient = FindHubClient(credentialStore)
    private val connectivity = ConnectivityMonitor(appContext)
    private val geocodingService = GeocodingService(appContext)
    private val coordinator = PollCoordinator()
    private val noticeCounter = AtomicLong(1L)

    private val demoStore: TagTrailStore by lazy {
        TagTrailStore(TagTrailDatabase.open(appContext, TagTrailDatabase.DEMO_DB_NAME))
    }
    private val liveStore: TagTrailStore by lazy {
        TagTrailStore(TagTrailDatabase.open(appContext, TagTrailDatabase.LIVE_DB_NAME))
    }

    private val _uiState = MutableStateFlow(TagTrailUiState())
    override val uiState: StateFlow<TagTrailUiState> = _uiState.asStateFlow()

    @Volatile private var activeJob: Job? = null
    private var cooldownJob: Job? = null
    private var soundJob: Job? = null
    private var ringingAutoClearJob: Job? = null

    init {
        observeConnectivity()
        bootstrap()
    }

    private fun currentStore(): TagTrailStore =
        if (_uiState.value.isDemoMode) demoStore else liveStore

    private fun currentProfileId(): String =
        if (_uiState.value.isDemoMode) DemoProvider.PROFILE_ID else FindHubClient.LIVE_PROFILE_ID

    private fun observeConnectivity() {
        scope.launch {
            connectivity.isConnected.collect { online ->
                _uiState.update { state ->
                    if (
                        state.isBusy ||
                        state.isDemoMode ||
                        state.connectionState == ConnectionState.LOADING ||
                        state.connectionState == ConnectionState.DISCONNECTED ||
                        state.connectionState == ConnectionState.AUTHENTICATION_REQUIRED ||
                        state.connectionState == ConnectionState.CREDENTIALS_LOCKED ||
                        state.connectionState == ConnectionState.POLLING
                    ) {
                        state
                    } else if (!online) {
                        state.copy(connectionState = ConnectionState.OFFLINE)
                    } else if (state.connectionState == ConnectionState.OFFLINE) {
                        state.copy(connectionState = ConnectionState.READY)
                    } else {
                        state
                    }
                }
            }
        }
    }

    private fun bootstrap() {
        launchOperation {
            val isDemo = prefs.getBoolean(KEY_DEMO_MODE, false)
            val onboardingComplete = prefs.getBoolean(KEY_ONBOARDING_COMPLETE, false)
            if (isDemo) {
                loadDemoSession()
            } else if (onboardingComplete && credentialStore.hasCredentials()) {
                loadLiveSession(showNoticeOnError = false)
            } else {
                coordinator.reset()
                _uiState.value = TagTrailUiState(
                    onboardingComplete = false,
                    isDemoMode = false,
                    connectionState = ConnectionState.DISCONNECTED,
                )
            }
        }
    }

    override fun enterDemo() {
        cancelAndSwitch {
            prefs.edit()
                .putBoolean(KEY_DEMO_MODE, true)
                .putBoolean(KEY_ONBOARDING_COMPLETE, true)
                .apply()
            PollWorker.cancel(appContext)
            coordinator.reset()
            resetUiDefaultsForModeSwitch(isDemo = true, onboardingComplete = true)
            loadDemoSession()
        }
    }

    override fun exitDemo() {
        cancelAndSwitch {
            prefs.edit().putBoolean(KEY_DEMO_MODE, false).apply()
            coordinator.reset()
            if (credentialStore.hasCredentials()) {
                prefs.edit().putBoolean(KEY_ONBOARDING_COMPLETE, true).apply()
                resetUiDefaultsForModeSwitch(isDemo = false, onboardingComplete = true)
                loadLiveSession(showNoticeOnError = true)
            } else {
                prefs.edit().putBoolean(KEY_ONBOARDING_COMPLETE, false).apply()
                PollWorker.cancel(appContext)
                _uiState.value = TagTrailUiState(
                    onboardingComplete = false,
                    isDemoMode = false,
                    connectionState = ConnectionState.DISCONNECTED,
                )
            }
        }
    }

    override suspend fun fetchUnlockUrl(): Result<String> = findHubClient.fetchUnlockUrl()

    override fun completeGoogleWebSignIn(auth: WebAuthPayload) {
        launchExclusive(busyConnectionState = ConnectionState.LOADING) {
            val result = findHubClient.authenticateWeb(
                auth = auth,
                onStage = { stage -> updateStage(stage) },
            )
            val bundle = result.getOrElse { error ->
                handleAuthFailure(error)
                return@launchExclusive
            }
            activateLiveAccount(bundle.username)
            emitNotice("Connected to Google Find Hub", isError = false)
        }
    }

    override fun importSecretsJson(jsonContent: String) {
        launchExclusive(busyConnectionState = ConnectionState.LOADING) {
            val result = findHubClient.importSecrets(
                jsonContent = jsonContent,
                onStage = { stage -> updateStage(stage) },
            )
            val bundle = result.getOrElse { error ->
                handleAuthFailure(error)
                return@launchExclusive
            }
            activateLiveAccount(bundle.username)
            emitNotice("Imported credentials successfully", isError = false)
        }
    }

    override fun reconnectGoogle() {
        launchExclusive(busyConnectionState = ConnectionState.LOADING) {
            if (_uiState.value.isDemoMode) return@launchExclusive
            liveStore.saveAccountState(authPaused = false)
            coordinator.authenticationRepaired()
            val devices = try {
                withContext(Dispatchers.IO) { findHubClient.listDevices() }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                handleOperationFailure(e)
                return@launchExclusive
            }
            liveStore.upsertDevices(devices)
            reloadStoreState(liveStore, FindHubClient.LIVE_PROFILE_ID)
            setReadyOrOffline()
            emitNotice("Reconnected to Google Find Hub", isError = false)
        }
    }

    override fun disconnectGoogle() {
        cancelAndSwitch {
            clearSoundState()
            PollWorker.cancel(appContext)
            withContext(Dispatchers.IO) {
                credentialStore.clear()
                liveStore.clearAccountState()
            }
            coordinator.reset()
            prefs.edit()
                .putBoolean(KEY_DEMO_MODE, false)
                .putBoolean(KEY_ONBOARDING_COMPLETE, false)
                .apply()
            _uiState.value = TagTrailUiState(
                onboardingComplete = false,
                isDemoMode = false,
                connectionState = ConnectionState.DISCONNECTED,
            )
            emitNotice("Disconnected Google account", isError = false)
        }
    }

    override fun cancelActiveOperation() {
        activeJob?.cancel()
        activeJob = null
        soundJob?.cancel()
        soundJob = null
        _uiState.update { state ->
            val fallbackState = when {
                !state.onboardingComplete -> ConnectionState.DISCONNECTED
                state.isDemoMode -> ConnectionState.READY
                !connectivity.isConnected.value -> ConnectionState.OFFLINE
                else -> ConnectionState.READY
            }
            state.copy(
                isBusy = false,
                soundBusyDeviceId = null,
                pollStageMessage = null,
                connectionState = if (state.connectionState == ConnectionState.POLLING || state.connectionState == ConnectionState.LOADING) {
                    fallbackState
                } else {
                    state.connectionState
                },
            )
        }
    }

    override fun refreshDevices() {
        launchExclusive(busyConnectionState = ConnectionState.LOADING) {
            val isDemo = _uiState.value.isDemoMode
            if (isDemo) {
                DemoProvider.seedIfEmpty(demoStore)
                reloadStoreState(demoStore, DemoProvider.PROFILE_ID)
                _uiState.update { it.copy(connectionState = ConnectionState.READY) }
                return@launchExclusive
            }
            if (!connectivity.isConnected.value) {
                _uiState.update { it.copy(connectionState = ConnectionState.OFFLINE) }
                emitNotice("You are offline. Reconnect to refresh trackers.", isError = true)
                return@launchExclusive
            }
            updateStage("loading-devices")
            val devices = try {
                withContext(Dispatchers.IO) { findHubClient.listDevices() }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                handleOperationFailure(e)
                return@launchExclusive
            }
            liveStore.upsertDevices(devices)
            liveStore.saveAccountState(authPaused = false)
            coordinator.authenticationRepaired()
            reloadStoreState(liveStore, FindHubClient.LIVE_PROFILE_ID)
            setReadyOrOffline()
            if (devices.isEmpty()) {
                emitNotice("No Find Hub trackers found on this account", isError = false)
            }
        }
    }

    override fun selectDevice(deviceId: String) {
        if (_uiState.value.selectedDeviceId == deviceId) return
        scope.launch {
            val store = currentStore()
            store.setSetting(SETTING_SELECTED_DEVICE, deviceId)
            _uiState.update { it.copy(selectedDeviceId = deviceId, selectedSightingId = null) }
            reloadObservationsAndPlaces(store, currentProfileId(), deviceId)
        }
    }

    override fun selectDeviceAndPoll(deviceId: String) {
        val current = _uiState.value
        val device = current.devices.firstOrNull { it.id == deviceId } ?: return
        launchExclusive(busyConnectionState = ConnectionState.POLLING) {
            val store = currentStore()
            store.setSetting(SETTING_SELECTED_DEVICE, deviceId)
            _uiState.update { it.copy(selectedDeviceId = deviceId, selectedSightingId = null) }
            reloadObservationsAndPlaces(store, currentProfileId(), deviceId)
            executePollInternal(device, store, currentProfileId(), isDemo = _uiState.value.isDemoMode)
        }
    }

    override fun setDeviceTracking(deviceId: String, enabled: Boolean) {
        scope.launch {
            val store = currentStore()
            store.setTracking(deviceId, enabled)
            val devices = store.devices(currentProfileId())
            _uiState.update { it.copy(devices = devices) }
            if (!_uiState.value.isDemoMode) {
                if (devices.any { it.trackingEnabled }) {
                    PollWorker.schedule(appContext, _uiState.value.pollIntervalMinutes)
                } else {
                    PollWorker.cancel(appContext)
                }
            }
        }
    }

    override fun locateNow() {
        val state = _uiState.value
        val device = state.selectedDevice ?: run {
            emitNotice("Select a tracker first", isError = true)
            return
        }
        launchExclusive(busyConnectionState = ConnectionState.POLLING) {
            executePollInternal(device, currentStore(), currentProfileId(), isDemo = state.isDemoMode)
        }
    }

    override fun startSound(deviceId: String?) {
        performSoundAction(deviceId = deviceId, shouldStart = true)
    }

    override fun stopSound(deviceId: String?) {
        performSoundAction(deviceId = deviceId, shouldStart = false)
    }

    private fun performSoundAction(deviceId: String?, shouldStart: Boolean) {
        val state = _uiState.value
        val targetId = deviceId ?: state.selectedDeviceId
        val device = targetId?.let { id -> state.devices.firstOrNull { it.id == id } } ?: run {
            emitNotice("Select a tracker first", isError = true)
            return
        }
        if (state.soundBusyDeviceId != null) return
        if (!state.isDemoMode && !connectivity.isConnected.value) {
            _uiState.update { it.copy(connectionState = ConnectionState.OFFLINE) }
            emitNotice("You are offline. Reconnect to play or stop sound.", isError = true)
            return
        }
        val isDemo = state.isDemoMode
        soundJob?.cancel()
        soundJob = scope.launch {
            _uiState.update { it.copy(soundBusyDeviceId = device.id) }
            try {
                // Intentionally bypasses PollCoordinator's 60s location-poll cooldown.
                val acknowledged = if (isDemo) {
                    delay(250L)
                    if (shouldStart) DemoProvider.startSound(device.id) else DemoProvider.stopSound(device.id)
                } else if (shouldStart) {
                    findHubClient.startSound(device.canonicId)
                } else {
                    findHubClient.stopSound(device.canonicId)
                }
                if (shouldStart) {
                    ringingAutoClearJob?.cancel()
                    _uiState.update {
                        it.copy(
                            soundBusyDeviceId = null,
                            ringingDeviceId = device.id,
                        )
                    }
                    ringingAutoClearJob = scope.launch {
                        delay(RINGING_AUTO_CLEAR_MS)
                        _uiState.update { current ->
                            if (current.ringingDeviceId == device.id) {
                                current.copy(ringingDeviceId = null)
                            } else {
                                current
                            }
                        }
                    }
                    val message = if (acknowledged) {
                        "Playing sound on ${device.name}"
                    } else {
                        "Sound request sent to ${device.name}"
                    }
                    emitNotice(message, isError = false)
                } else {
                    ringingAutoClearJob?.cancel()
                    _uiState.update { current ->
                        current.copy(
                            soundBusyDeviceId = null,
                            ringingDeviceId = if (current.ringingDeviceId == device.id) null else current.ringingDeviceId,
                        )
                    }
                    val message = if (acknowledged) {
                        "Stopped sound on ${device.name}"
                    } else {
                        "Stop sound sent to ${device.name}"
                    }
                    emitNotice(message, isError = false)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                val failure = e as? FindHubFailure
                _uiState.update { it.copy(soundBusyDeviceId = null) }
                emitNotice(
                    humanErrorMessage(e),
                    isError = true,
                    needsReconnect = failure?.code == FindHubFailureCode.AUTHENTICATION_REQUIRED ||
                        failure?.code == FindHubFailureCode.CREDENTIALS_LOCKED,
                )
            } finally {
                _uiState.update { current ->
                    if (current.soundBusyDeviceId == device.id) {
                        current.copy(soundBusyDeviceId = null)
                    } else {
                        current
                    }
                }
            }
        }
    }

    private fun clearSoundState() {
        soundJob?.cancel()
        soundJob = null
        ringingAutoClearJob?.cancel()
        ringingAutoClearJob = null
    }

    override fun selectSighting(sightingId: String?) {
        _uiState.update { it.copy(selectedSightingId = sightingId) }
    }

    override fun setHistoryWindow(window: HistoryWindow) {
        scope.launch {
            val store = currentStore()
            store.setSetting(SETTING_HISTORY_WINDOW, window.name)
            _uiState.update { it.copy(historyWindow = window) }
            val deviceId = _uiState.value.selectedDeviceId ?: return@launch
            reloadObservationsAndPlaces(store, currentProfileId(), deviceId)
        }
    }

    override fun setSearchQuery(query: String) {
        _uiState.update { state ->
            state.copy(
                searchQuery = query,
                filteredGroups = filterGroups(state.groups, query),
            )
        }
    }

    override fun setSimplifiedDisplay(enabled: Boolean) {
        scope.launch {
            currentStore().setSetting(SETTING_SIMPLIFIED_DISPLAY, enabled.toString())
            _uiState.update { state ->
                val groups = Simplifier.groups(state.observations, enabled)
                state.copy(
                    simplifiedDisplay = enabled,
                    groups = groups,
                    filteredGroups = filterGroups(groups, state.searchQuery),
                )
            }
        }
    }

    override fun setPollIntervalMinutes(minutes: Int) {
        val clamped = minutes.coerceIn(5, 1440)
        scope.launch {
            currentStore().setSetting(SETTING_POLL_INTERVAL, clamped.toString())
            _uiState.update { it.copy(pollIntervalMinutes = clamped) }
            if (!_uiState.value.isDemoMode && _uiState.value.devices.any { it.trackingEnabled }) {
                PollWorker.schedule(appContext, clamped)
            }
        }
    }

    override fun setRetentionDays(days: Int) {
        val clamped = days.coerceIn(1, 3650)
        scope.launch {
            val store = currentStore()
            store.setSetting(SETTING_RETENTION_DAYS, clamped.toString())
            store.retain(System.currentTimeMillis() - clamped * DAY_MS)
            _uiState.update { it.copy(retentionDays = clamped) }
            reloadStoreState(store, currentProfileId())
        }
    }

    override fun setMapStyle(style: MapStyleOption) {
        scope.launch {
            currentStore().setSetting(SETTING_MAP_STYLE, style.name)
            _uiState.update { it.copy(mapStyle = style) }
        }
    }

    override fun setMovementAlertsEnabled(enabled: Boolean) {
        scope.launch {
            if (enabled) MovementNotifier.ensureChannel(appContext)
            currentStore().setSetting(SETTING_MOVEMENT_ALERTS_ENABLED, enabled.toString())
            _uiState.update { it.copy(movementAlertsEnabled = enabled) }
        }
    }

    override fun setMovementSensitivity(sensitivity: MovementSensitivity) {
        scope.launch {
            currentStore().setSetting(SETTING_MOVEMENT_SENSITIVITY, sensitivity.name)
            _uiState.update { it.copy(movementSensitivity = sensitivity) }
        }
    }

    override fun saveSemanticPlace(deviceId: String?, label: String, latitude: Double, longitude: Double) {
        val trimmed = label.trim()
        if (trimmed.isEmpty() || !latitude.isFinite() || !longitude.isFinite() || latitude !in -90.0..90.0 || longitude !in -180.0..180.0) {
            emitNotice("Enter a valid place name and coordinates", isError = true)
            return
        }
        scope.launch {
            val store = currentStore()
            val profileId = currentProfileId()
            store.saveSemanticPlace(
                com.tagtrail.core.SemanticPlace(
                    id = UUID.randomUUID().toString(),
                    profileId = profileId,
                    deviceId = deviceId,
                    label = trimmed,
                    latitude = latitude,
                    longitude = longitude,
                ),
            )
            val places = store.semanticPlaces(profileId, _uiState.value.selectedDeviceId)
            _uiState.update { it.copy(semanticPlaces = places) }
            emitNotice("Saved place \"$trimmed\"", isError = false)
        }
    }

    override fun deleteSemanticPlace(placeId: String) {
        scope.launch {
            val store = currentStore()
            store.deleteSemanticPlace(placeId)
            val places = store.semanticPlaces(currentProfileId(), _uiState.value.selectedDeviceId)
            _uiState.update { it.copy(semanticPlaces = places) }
        }
    }

    override fun deleteSelectedDeviceHistory() {
        val deviceId = _uiState.value.selectedDeviceId ?: return
        scope.launch {
            val store = currentStore()
            store.deleteHistory(deviceId)
            reloadStoreState(store, currentProfileId())
            emitNotice("Cleared tracker history", isError = false)
        }
    }

    override suspend fun buildCsvForSelectedDevice(): Result<Pair<String, String>> = withContext(Dispatchers.IO) {
        runCatching {
            val state = _uiState.value
            val device = state.selectedDevice ?: error("No tracker selected")
            val store = currentStore()
            val observations = store.observations(device.id, sinceMs = null, limit = 100_000)
            val localeTag = Locale.getDefault().toLanguageTag()
            val addressesByKey = store.resolvedAddressesByKey(localeTag)
            val addressesById = buildMap<String, String> {
                for (row in observations) {
                    val lat = row.latitude ?: continue
                    val lon = row.longitude ?: continue
                    addressesByKey[GeocodingService.cacheKey(lat, lon)]?.let { put(row.id, it) }
                }
            }
            val csv = CsvExporter.export(device.name, observations, addressesById)
            val safeName = device.name.lowercase(Locale.US)
                .replace(Regex("[^a-z0-9]+"), "-")
                .trim('-')
                .ifEmpty { "tracker" }
            "$safeName-history.csv" to csv
        }
    }

    override fun dismissStatus() {
        _uiState.update { it.copy(statusNotice = null) }
    }

    override fun notifyStatus(message: String, isError: Boolean) {
        emitNotice(message, isError = isError)
    }

    private suspend fun loadDemoSession() {
        DemoProvider.seedIfEmpty(demoStore)
        val settings = loadSettings(demoStore)
        coordinator.restoreState(demoStore.accountState().notBeforeMs, authPaused = false)
        _uiState.update {
            it.copy(
                onboardingComplete = true,
                isDemoMode = true,
                connectionState = ConnectionState.READY,
                accountEmail = "Demo Mode",
                historyWindow = settings.historyWindow,
                simplifiedDisplay = settings.simplifiedDisplay,
                pollIntervalMinutes = settings.pollIntervalMinutes,
                retentionDays = settings.retentionDays,
                mapStyle = settings.mapStyle,
                movementAlertsEnabled = settings.movementAlertsEnabled,
                movementSensitivity = settings.movementSensitivity,
            )
        }
        reloadStoreState(demoStore, DemoProvider.PROFILE_ID)
        startCooldownTicker()
    }

    private suspend fun loadLiveSession(showNoticeOnError: Boolean) {
        val accountState = liveStore.accountState()
        val storedBundle = try {
            withContext(Dispatchers.IO) { credentialStore.load() }
        } catch (e: FindHubFailure) {
            _uiState.update {
                it.copy(
                    onboardingComplete = true,
                    isDemoMode = false,
                    connectionState = ConnectionState.CREDENTIALS_LOCKED,
                    accountEmail = accountState.email,
                )
            }
            if (showNoticeOnError) emitNotice(humanErrorMessage(e), isError = true, needsReconnect = true)
            return
        }
        if (storedBundle == null) {
            prefs.edit().putBoolean(KEY_ONBOARDING_COMPLETE, false).apply()
            _uiState.value = TagTrailUiState(
                onboardingComplete = false,
                isDemoMode = false,
                connectionState = ConnectionState.DISCONNECTED,
            )
            return
        }

        val settings = loadSettings(liveStore)
        coordinator.restoreState(accountState.notBeforeMs, accountState.authPaused)
        liveStore.retain(System.currentTimeMillis() - settings.retentionDays * DAY_MS)

        val resolvedState = when {
            accountState.authPaused -> ConnectionState.AUTHENTICATION_REQUIRED
            !connectivity.isConnected.value -> ConnectionState.OFFLINE
            else -> ConnectionState.READY
        }

        _uiState.update {
            it.copy(
                onboardingComplete = true,
                isDemoMode = false,
                connectionState = resolvedState,
                accountEmail = accountState.email ?: storedBundle.username,
                historyWindow = settings.historyWindow,
                simplifiedDisplay = settings.simplifiedDisplay,
                pollIntervalMinutes = settings.pollIntervalMinutes,
                retentionDays = settings.retentionDays,
                mapStyle = settings.mapStyle,
                movementAlertsEnabled = settings.movementAlertsEnabled,
                movementSensitivity = settings.movementSensitivity,
            )
        }
        reloadStoreState(liveStore, FindHubClient.LIVE_PROFILE_ID)
        startCooldownTicker()
        if (_uiState.value.devices.any { it.trackingEnabled }) {
            PollWorker.schedule(appContext, settings.pollIntervalMinutes)
        }
    }

    private suspend fun activateLiveAccount(email: String) {
        PollWorker.cancel(appContext)
        prefs.edit()
            .putBoolean(KEY_DEMO_MODE, false)
            .putBoolean(KEY_ONBOARDING_COMPLETE, true)
            .apply()
        coordinator.reset()
        liveStore.saveAccountState(email = email, notBeforeMs = 0L, authPaused = false)
        resetUiDefaultsForModeSwitch(isDemo = false, onboardingComplete = true)
        val settings = loadSettings(liveStore)
        _uiState.update {
            it.copy(
                onboardingComplete = true,
                isDemoMode = false,
                accountEmail = email,
                historyWindow = settings.historyWindow,
                simplifiedDisplay = settings.simplifiedDisplay,
                pollIntervalMinutes = settings.pollIntervalMinutes,
                retentionDays = settings.retentionDays,
                mapStyle = settings.mapStyle,
                movementAlertsEnabled = settings.movementAlertsEnabled,
                movementSensitivity = settings.movementSensitivity,
            )
        }
        updateStage("loading-devices")
        val devices = try {
            withContext(Dispatchers.IO) { findHubClient.listDevices() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            reloadStoreState(liveStore, FindHubClient.LIVE_PROFILE_ID)
            handleOperationFailure(e)
            return
        }
        liveStore.upsertDevices(devices)
        reloadStoreState(liveStore, FindHubClient.LIVE_PROFILE_ID)
        setReadyOrOffline()
        startCooldownTicker()
    }

    private suspend fun executePollInternal(
        device: TrackerDevice,
        store: TagTrailStore,
        profileId: String,
        isDemo: Boolean,
    ) {
        if (!isDemo && !connectivity.isConnected.value) {
            _uiState.update { it.copy(connectionState = ConnectionState.OFFLINE) }
            emitNotice("You are offline. Reconnect before locating.", isError = true)
            return
        }
        val persistence = object : PollPersistence {
            override suspend fun getNotBeforeMs(): Long = store.accountState().notBeforeMs
            override suspend fun setNotBeforeMs(notBeforeMs: Long) {
                store.saveAccountState(notBeforeMs = notBeforeMs)
            }

            override suspend fun ingest(sightings: List<Sighting>): Int = store.ingest(sightings)

            override suspend fun recordPoll(
                deviceId: String,
                attemptMs: Long,
                completedMs: Long,
                classification: String,
                insertedCount: Int,
                errorCode: String?,
            ) {
                store.recordPoll(deviceId, attemptMs, completedMs, classification, insertedCount, errorCode)
            }
        }

        val outcome = try {
            coordinator.poll(device, persistence) {
                if (isDemo) {
                    updateStage("trail-requested")
                    delay(350L)
                    updateStage("decrypting")
                    DemoProvider.poll(device)
                } else {
                    findHubClient.pollDevice(
                        device = device,
                        onStage = { stage -> updateStage(stage) },
                    )
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            startCooldownTicker()
            if (e is FindHubFailure && (e.code == FindHubFailureCode.AUTHENTICATION_REQUIRED || e.code == FindHubFailureCode.CREDENTIALS_LOCKED)) {
                store.saveAccountState(authPaused = true)
            }
            handleOperationFailure(e)
            return
        }

        startCooldownTicker()
        val retentionDays = _uiState.value.retentionDays
        store.retain(System.currentTimeMillis() - retentionDays * DAY_MS)
        reloadStoreState(store, profileId)
        setReadyOrOffline()

        // Evaluate continuous movement notifications after foreground polls.
        if (outcome.insertedCount > 0 || !isDemo) {
            runCatching {
                evaluateMovementAlerts(appContext, store, device, System.currentTimeMillis())
            }
        }

        // Opportunistic opt-in reverse geocoding only when live and enabled via setting.
        val geocodeEnabled = store.setting(SETTING_GEOCODING_ENABLED)?.toBoolean() == true
        val latest = _uiState.value.latestObservation
        if (geocodeEnabled && !isDemo && latest != null) {
            scope.launch {
                runCatching { geocodingService.resolveAddress(store, latest, enabled = true, isDemo = false) }
            }
        }

        val message = when {
            outcome.insertedCount > 0 && outcome.rejectedCount > 0 ->
                "Added ${outcome.insertedCount} new sightings (${outcome.rejectedCount} skipped)"
            outcome.insertedCount > 0 ->
                "Added ${outcome.insertedCount} new ${if (outcome.insertedCount == 1) "sighting" else "sightings"}"
            outcome.rejectedCount > 0 ->
                "No valid sightings (${outcome.rejectedCount} could not be decrypted)"
            else ->
                "Up to date — no new sightings"
        }
        emitNotice(message, isError = false)
    }

    private suspend fun reloadStoreState(store: TagTrailStore, profileId: String) {
        val devices = store.devices(profileId)
        val latestByDevice = store.latestSightingsByDevice(profileId)
        val savedSelection = store.setting(SETTING_SELECTED_DEVICE)
        val selectedDeviceId = when {
            savedSelection != null && devices.any { it.id == savedSelection } -> savedSelection
            _uiState.value.selectedDeviceId != null && devices.any { it.id == _uiState.value.selectedDeviceId } ->
                _uiState.value.selectedDeviceId
            else -> devices.firstOrNull()?.id
        }
        _uiState.update {
            it.copy(
                devices = devices,
                deviceLatestSightings = latestByDevice,
                selectedDeviceId = selectedDeviceId,
            )
        }
        if (selectedDeviceId != null) {
            reloadObservationsAndPlaces(store, profileId, selectedDeviceId)
        } else {
            _uiState.update {
                it.copy(
                    observations = emptyList(),
                    latestObservation = null,
                    groups = emptyList(),
                    filteredGroups = emptyList(),
                    trailSegments = emptyList(),
                    semanticPlaces = emptyList(),
                    trimmedMapPointCount = 0,
                )
            }
        }
    }

    private suspend fun reloadObservationsAndPlaces(
        store: TagTrailStore,
        profileId: String,
        deviceId: String,
    ) {
        val state = _uiState.value
        val sinceMs = state.historyWindow.durationMs?.let { duration ->
            (System.currentTimeMillis() - duration).coerceAtLeast(0L)
        }
        val observations = store.latestObservations(deviceId, sinceMs = sinceMs, limit = MAX_LOADED_OBSERVATIONS)
        val places = store.semanticPlaces(profileId, deviceId)
        val allSegmentsSource = if (observations.size > MAX_MAP_POINTS) {
            observations.takeLast(MAX_MAP_POINTS)
        } else {
            observations
        }
        val trimmedCount = (observations.size - allSegmentsSource.size).coerceAtLeast(0)
        val groups = Simplifier.groups(observations, state.simplifiedDisplay)
        val latest = observations.lastOrNull() ?: store.latestSightingsByDevice(profileId)[deviceId]
        val latestMap = state.deviceLatestSightings.toMutableMap().apply {
            if (latest != null) put(deviceId, latest) else remove(deviceId)
        }
        _uiState.update {
            it.copy(
                observations = observations,
                latestObservation = latest,
                deviceLatestSightings = latestMap,
                groups = groups,
                filteredGroups = filterGroups(groups, it.searchQuery),
                trailSegments = Simplifier.segments(allSegmentsSource),
                semanticPlaces = places,
                trimmedMapPointCount = trimmedCount,
            )
        }
    }

    private data class StoredSettings(
        val historyWindow: HistoryWindow = HistoryWindow.TWENTY_FOUR_HOURS,
        val simplifiedDisplay: Boolean = true,
        val pollIntervalMinutes: Int = DEFAULT_POLL_INTERVAL_MINUTES,
        val retentionDays: Int = DEFAULT_RETENTION_DAYS,
        val mapStyle: MapStyleOption = MapStyleOption.AUTO,
        val movementAlertsEnabled: Boolean = false,
        val movementSensitivity: MovementSensitivity = MovementSensitivity.BALANCED,
    )

    private suspend fun loadSettings(store: TagTrailStore): StoredSettings {
        val window = store.setting(SETTING_HISTORY_WINDOW)
            ?.let { raw -> HistoryWindow.entries.firstOrNull { it.name == raw } }
            ?: HistoryWindow.TWENTY_FOUR_HOURS
        val simplified = store.setting(SETTING_SIMPLIFIED_DISPLAY)?.toBooleanStrictOrNull() ?: true
        val pollMinutes = store.setting(SETTING_POLL_INTERVAL)?.toIntOrNull()?.coerceIn(5, 1440)
            ?: DEFAULT_POLL_INTERVAL_MINUTES
        val retention = store.setting(SETTING_RETENTION_DAYS)?.toIntOrNull()?.coerceIn(1, 3650)
            ?: DEFAULT_RETENTION_DAYS
        val mapStyle = store.setting(SETTING_MAP_STYLE)
            ?.let { raw -> MapStyleOption.entries.firstOrNull { it.name == raw } }
            ?: MapStyleOption.AUTO
        val movementAlertsEnabled = store.setting(SETTING_MOVEMENT_ALERTS_ENABLED)?.toBooleanStrictOrNull() ?: false
        val movementSensitivity = store.setting(SETTING_MOVEMENT_SENSITIVITY)
            ?.let { raw -> MovementSensitivity.entries.firstOrNull { it.name == raw } }
            ?: MovementSensitivity.BALANCED
        return StoredSettings(
            window,
            simplified,
            pollMinutes,
            retention,
            mapStyle,
            movementAlertsEnabled,
            movementSensitivity,
        )
    }

    private fun resetUiDefaultsForModeSwitch(isDemo: Boolean, onboardingComplete: Boolean) {
        clearSoundState()
        _uiState.value = TagTrailUiState(
            onboardingComplete = onboardingComplete,
            isDemoMode = isDemo,
            isBusy = true,
            connectionState = ConnectionState.LOADING,
        )
    }

    private fun startCooldownTicker() {
        cooldownJob?.cancel()
        cooldownJob = scope.launch {
            while (isActive) {
                val remainingMs = coordinator.remainingCooldownMs()
                val seconds = if (remainingMs <= 0L) 0 else ceil(remainingMs / 1000.0).toInt()
                _uiState.update { state ->
                    val nextConn = if (
                        seconds == 0 &&
                        state.connectionState == ConnectionState.RATE_LIMITED &&
                        !state.isBusy
                    ) {
                        if (state.isDemoMode || connectivity.isConnected.value) ConnectionState.READY else ConnectionState.OFFLINE
                    } else {
                        state.connectionState
                    }
                    state.copy(cooldownRemainingSeconds = seconds, connectionState = nextConn)
                }
                if (seconds == 0) break
                delay(1_000L)
            }
        }
    }

    private fun launchOperation(block: suspend () -> Unit) {
        activeJob?.cancel()
        activeJob = scope.launch {
            block()
        }
    }

    private fun cancelAndSwitch(block: suspend () -> Unit) {
        activeJob?.cancel()
        cooldownJob?.cancel()
        activeJob = scope.launch {
            block()
        }
    }

    private fun launchExclusive(
        busyConnectionState: ConnectionState,
        block: suspend () -> Unit,
    ) {
        if (_uiState.value.isBusy) return
        activeJob = scope.launch {
            _uiState.update {
                it.copy(
                    isBusy = true,
                    pollStageMessage = null,
                    connectionState = busyConnectionState,
                )
            }
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                handleOperationFailure(e)
            } finally {
                _uiState.update { it.copy(isBusy = false, pollStageMessage = null) }
            }
        }
    }

    private fun updateStage(stage: String) {
        val label = when (stage) {
            "registering-push" -> "Registering push channel…"
            "exchanging-token" -> "Signing in to Google…"
            "unlocking-keys" -> "Unlocking encryption keys…"
            "loading-devices" -> "Loading trackers…"
            "fcm-connecting" -> "Connecting to push service…"
            "trail-requested" -> "Requesting location trail…"
            "push-received" -> "Receiving tracker update…"
            "current-requested" -> "Requesting latest location…"
            "reregistering-fcm" -> "Refreshing push channel…"
            "decrypting" -> "Decrypting location data…"
            else -> stage
        }
        _uiState.update { it.copy(pollStageMessage = label) }
    }

    private fun setReadyOrOffline() {
        _uiState.update { state ->
            val next = if (state.isDemoMode || connectivity.isConnected.value) {
                ConnectionState.READY
            } else {
                ConnectionState.OFFLINE
            }
            state.copy(connectionState = next)
        }
    }

    private fun handleAuthFailure(error: Throwable) {
        val failure = error as? FindHubFailure
        val targetState = if (_uiState.value.onboardingComplete) {
            when (failure?.code) {
                FindHubFailureCode.CREDENTIALS_LOCKED -> ConnectionState.CREDENTIALS_LOCKED
                FindHubFailureCode.RATE_LIMITED -> ConnectionState.RATE_LIMITED
                FindHubFailureCode.NETWORK_UNAVAILABLE -> ConnectionState.OFFLINE
                else -> ConnectionState.AUTHENTICATION_REQUIRED
            }
        } else {
            ConnectionState.DISCONNECTED
        }
        _uiState.update { it.copy(connectionState = targetState) }
        emitNotice(
            humanErrorMessage(error, includeDiagnostic = true),
            isError = true,
            needsReconnect = failure?.code == FindHubFailureCode.AUTHENTICATION_REQUIRED ||
                failure?.code == FindHubFailureCode.CREDENTIALS_LOCKED,
        )
    }

    private fun handleOperationFailure(error: Throwable) {
        val failure = error as? FindHubFailure
        val (connState, needsReconnect) = when (failure?.code) {
            FindHubFailureCode.AUTHENTICATION_REQUIRED -> ConnectionState.AUTHENTICATION_REQUIRED to true
            FindHubFailureCode.CREDENTIALS_LOCKED -> ConnectionState.CREDENTIALS_LOCKED to true
            FindHubFailureCode.RATE_LIMITED -> ConnectionState.RATE_LIMITED to false
            FindHubFailureCode.NETWORK_UNAVAILABLE -> ConnectionState.OFFLINE to false
            else -> ConnectionState.ERROR to false
        }
        _uiState.update { it.copy(connectionState = connState) }
        emitNotice(humanErrorMessage(error), isError = true, needsReconnect = needsReconnect)
    }

    private fun humanErrorMessage(error: Throwable, includeDiagnostic: Boolean = false): String {
        val failure = error as? FindHubFailure
        val base = when (failure?.code) {
            FindHubFailureCode.AUTHENTICATION_REQUIRED -> "Google sign-in expired or was rejected. Reconnect to continue."
            FindHubFailureCode.CREDENTIALS_LOCKED -> "Stored credentials could not be unlocked. Reconnect your Google account."
            FindHubFailureCode.UNSUPPORTED_DEVICE -> "This tracker is not available on the connected account."
            FindHubFailureCode.RATE_LIMITED -> {
                val waitMs = failure.retryAfterMs
                val waitSec = waitMs?.let { ceil(it / 1000.0).toInt().coerceAtLeast(1) }
                if (waitSec != null) "Cooling down. Try again in ${waitSec}s." else "Google rate-limited requests. Try again shortly."
            }
            FindHubFailureCode.NETWORK_UNAVAILABLE -> "Network unavailable. Check your connection and try again."
            FindHubFailureCode.TIMEOUT -> "Timed out waiting for a tracker update."
            FindHubFailureCode.DECRYPTION_ERROR -> "Could not decrypt tracker encryption keys or location reports."
            FindHubFailureCode.PROTOCOL_ERROR -> "Unexpected response from Google Find Hub."
            else -> "Operation failed. Please try again."
        }
        val detail = if (includeDiagnostic) sanitizeNoticeDetail(failure?.message) else null
        return if (detail != null && detail != failure?.code?.wireCode) "$base ($detail)" else base
    }

    private fun sanitizeNoticeDetail(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty() || '@' in trimmed) return null
        if (!SAFE_DIAGNOSTIC_REGEX.matches(trimmed)) return null
        return trimmed.take(80)
    }

    private fun emitNotice(message: String, isError: Boolean, needsReconnect: Boolean = false) {
        _uiState.update {
            it.copy(
                statusNotice = StatusNotice(
                    id = noticeCounter.getAndIncrement(),
                    message = message,
                    isError = isError,
                    needsReconnect = needsReconnect,
                ),
            )
        }
    }

    private fun filterGroups(groups: List<SightingGroup>, query: String): List<SightingGroup> {
        val needle = query.trim().lowercase(Locale.getDefault())
        if (needle.isEmpty()) return groups
        return groups.filter { group ->
            val rep = group.representative
            val label = rep.semanticLabel?.lowercase(Locale.getDefault()).orEmpty()
            val source = rep.source.lowercase(Locale.getDefault())
            val timeText = Formatters.absoluteTime(rep.effectiveTimeMs).lowercase(Locale.getDefault())
            val coordsText = if (rep.latitude != null && rep.longitude != null) {
                Formatters.coordinates(rep.latitude, rep.longitude).lowercase(Locale.getDefault())
            } else {
                ""
            }
            needle in label || needle in source || needle in timeText || needle in coordsText ||
                group.members.any { m -> m.semanticLabel?.lowercase(Locale.getDefault())?.contains(needle) == true }
        }
    }

    companion object {
        const val PREFS_NAME = "tagtrail_prefs"
        const val KEY_DEMO_MODE = "is_demo_mode"
        const val KEY_ONBOARDING_COMPLETE = "onboarding_complete"
        const val SETTING_SELECTED_DEVICE = "selected_device_id"
        const val SETTING_HISTORY_WINDOW = "history_window"
        const val SETTING_SIMPLIFIED_DISPLAY = "simplified_display"
        const val SETTING_POLL_INTERVAL = "poll_interval_minutes"
        const val SETTING_RETENTION_DAYS = "retention_days"
        const val SETTING_MAP_STYLE = "map_style"
        const val SETTING_GEOCODING_ENABLED = "geocoding_enabled"
        const val SETTING_MOVEMENT_ALERTS_ENABLED = "movement_alerts_enabled"
        const val SETTING_MOVEMENT_SENSITIVITY = "movement_sensitivity"
        const val DEFAULT_POLL_INTERVAL_MINUTES = 15
        const val DEFAULT_RETENTION_DAYS = 90
        private const val RINGING_AUTO_CLEAR_MS = 60_000L
        private const val DAY_MS = 86_400_000L
        private const val MAX_LOADED_OBSERVATIONS = 5_000
        private const val MAX_MAP_POINTS = 2_000
        private val SAFE_DIAGNOSTIC_REGEX = Regex("""^[A-Za-z0-9_.:/\- ]+$""")

        fun movementLastSightingKey(deviceId: String): String = "movement_last_sighting:$deviceId"
        fun movementLastTimeKey(deviceId: String): String = "movement_last_time:$deviceId"

        suspend fun evaluateMovementAlerts(
            context: Context,
            store: TagTrailStore,
            device: TrackerDevice,
            nowMs: Long = System.currentTimeMillis(),
        ) {
            val enabled = store.setting(SETTING_MOVEMENT_ALERTS_ENABLED)?.toBooleanStrictOrNull() ?: false
            if (!enabled) return
            val sensitivity = store.setting(SETTING_MOVEMENT_SENSITIVITY)
                ?.let { raw -> MovementSensitivity.entries.firstOrNull { it.name == raw } }
                ?: MovementSensitivity.BALANCED
            val latestDevice = store.devices(device.profileId).firstOrNull { it.id == device.id } ?: device
            val observations = store.latestObservations(
                deviceId = latestDevice.id,
                sinceMs = (nowMs - sensitivity.windowMs).coerceAtLeast(0L),
                limit = 50,
            )
            val lastSightingId = store.setting(movementLastSightingKey(latestDevice.id))
            val lastNotifiedAtMs = store.setting(movementLastTimeKey(latestDevice.id))?.toLongOrNull()
            val alert = MovementDetector.detect(
                device = latestDevice,
                observations = observations,
                sensitivity = sensitivity,
                lastNotifiedSightingId = lastSightingId,
                lastNotifiedAtMs = lastNotifiedAtMs,
                nowMs = nowMs,
            ) ?: return
            if (MovementNotifier.notify(context, alert)) {
                store.setSetting(movementLastSightingKey(latestDevice.id), alert.triggerSightingId)
                store.setSetting(movementLastTimeKey(latestDevice.id), alert.detectedAtMs.toString())
            }
        }
    }
}
