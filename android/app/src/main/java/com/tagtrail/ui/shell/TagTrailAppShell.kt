package com.tagtrail.ui.shell

import androidx.activity.compose.BackHandler
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Devices
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.Map
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Map
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.tagtrail.core.SemanticPlace
import com.tagtrail.core.Sighting
import com.tagtrail.core.TagTrailController
import com.tagtrail.core.TagTrailUiState
import com.tagtrail.ui.auth.GoogleSignInScreen
import com.tagtrail.ui.components.SemanticPlaceDialog
import com.tagtrail.ui.components.SightingDetailSheet
import com.tagtrail.ui.components.TagTrailBrandMark
import com.tagtrail.ui.components.rememberNowEpochMs
import com.tagtrail.ui.history.HistoryScreen
import com.tagtrail.ui.map.MapScreen
import com.tagtrail.ui.onboarding.OnboardingScreen
import com.tagtrail.ui.settings.SettingsScreen
import com.tagtrail.ui.theme.TagTrailThemeTokens
import com.tagtrail.ui.trackers.TrackersScreen

private enum class AppTab(
    val label: String,
    val icon: ImageVector,
    val selectedIcon: ImageVector,
) {
    MAP("Map", Icons.Outlined.Map, Icons.Rounded.Map),
    HISTORY("History", Icons.Outlined.History, Icons.Rounded.History),
    TRACKERS("Trackers", Icons.Outlined.Devices, Icons.Rounded.Devices),
    SETTINGS("Settings", Icons.Outlined.Settings, Icons.Rounded.Settings),
}

private data class SemanticMapperRequest(
    val deviceId: String?,
    val label: String,
    val existing: SemanticPlace?,
)

@Composable
fun TagTrailRoot(
    controller: TagTrailController,
    uiState: TagTrailUiState,
    isDarkTheme: Boolean,
) {
    val palette = TagTrailThemeTokens.palette
    val reducedMotion = TagTrailThemeTokens.reducedMotion
    val nowMs = rememberNowEpochMs()

    var showingGoogleSignIn by rememberSaveable { mutableStateOf(false) }
    var activeTab by rememberSaveable { mutableStateOf(AppTab.MAP) }
    var detailSightingId by rememberSaveable { mutableStateOf<String?>(null) }
    var mapFocusToken by remember { mutableIntStateOf(0) }
    var mapperRequest by remember { mutableStateOf<SemanticMapperRequest?>(null) }

    val snackbarHostState = remember { SnackbarHostState() }

    val showWorkspace = uiState.onboardingComplete || uiState.isDemoMode
    val screenKey = when {
        showingGoogleSignIn -> "auth"
        !showWorkspace -> "onboarding"
        else -> "workspace"
    }

    LaunchedEffect(uiState.statusNotice?.id, showWorkspace, showingGoogleSignIn) {
        if (!showWorkspace || showingGoogleSignIn) return@LaunchedEffect
        val notice = uiState.statusNotice ?: return@LaunchedEffect
        val result = snackbarHostState.showSnackbar(
            message = notice.message,
            actionLabel = if (notice.needsReconnect) "Sign in" else null,
            duration = if (notice.isError) SnackbarDuration.Long else SnackbarDuration.Short,
        )
        if (result == SnackbarResult.ActionPerformed && notice.needsReconnect) {
            showingGoogleSignIn = true
        }
        controller.dismissStatus()
    }

    Crossfade(
        targetState = screenKey,
        animationSpec = tween(durationMillis = if (reducedMotion) 0 else 200),
        label = "rootCrossfade",
    ) { target ->
        when (target) {
            "auth" -> GoogleSignInScreen(
                fetchUnlockUrl = { controller.fetchUnlockUrl() },
                onComplete = { payload ->
                    showingGoogleSignIn = false
                    controller.completeGoogleWebSignIn(payload)
                },
                onClose = { showingGoogleSignIn = false },
            )

            "onboarding" -> OnboardingScreen(
                uiState = uiState,
                onSignInWithGoogle = { showingGoogleSignIn = true },
                onExploreDemo = { controller.enterDemo() },
                onImportSecretsJson = { json -> controller.importSecretsJson(json) },
                onImportError = { msg -> controller.notifyStatus(msg, isError = true) },
                onCancelOperation = { controller.cancelActiveOperation() },
                onDismissStatus = { controller.dismissStatus() },
            )

            else -> {
                BackHandler(enabled = activeTab != AppTab.MAP && detailSightingId == null && mapperRequest == null) {
                    activeTab = AppTab.MAP
                }

                BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
                    val useRail = maxWidth >= 600.dp

                    val contentBody: @Composable (Modifier) -> Unit = { bodyModifier ->
                        Box(modifier = bodyModifier) {
                            // Keep MapScreen composed across tab switches so MapView & CARTO tiles stay alive.
                            MapScreen(
                                uiState = uiState,
                                isDarkTheme = isDarkTheme,
                                nowMs = nowMs,
                                onSelectDevice = { controller.selectDevice(it) },
                                onSelectSighting = { sightingId ->
                                    controller.selectSighting(sightingId)
                                },
                                onOpenSightingDetails = { sighting ->
                                    controller.selectSighting(sighting.id)
                                    detailSightingId = sighting.id
                                },
                                onLocateNow = { controller.locateNow() },
                                onStartSound = { controller.startSound(it) },
                                onStopSound = { controller.stopSound(it) },
                                onCancelOperation = { controller.cancelActiveOperation() },
                                onSetMapStyle = { controller.setMapStyle(it) },
                                onSetHistoryWindow = { controller.setHistoryWindow(it) },
                                onOpenHistoryTab = { activeTab = AppTab.HISTORY },
                                onOpenMapsError = { controller.notifyStatus(it, isError = true) },
                                isVisible = activeTab == AppTab.MAP,
                                focusRequestId = mapFocusToken,
                                applyBottomSystemBarInset = useRail,
                                modifier = Modifier
                                    .fillMaxSize()
                                    .zIndex(if (activeTab == AppTab.MAP) 1f else 0f)
                                    .graphicsLayer { alpha = if (activeTab == AppTab.MAP) 1f else 0f }
                                    .then(if (activeTab == AppTab.MAP) Modifier else Modifier.clearAndSetSemantics {}),
                            )

                            val overlayTab = activeTab.takeIf { it != AppTab.MAP }
                            if (overlayTab != null) {
                                Crossfade(
                                    targetState = overlayTab,
                                    animationSpec = tween(durationMillis = if (reducedMotion) 0 else 160),
                                    label = "tabCrossfade",
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .zIndex(2f)
                                        .background(palette.canvas),
                                ) { tab ->
                                    when (tab) {
                                        AppTab.HISTORY -> HistoryScreen(
                                            uiState = uiState,
                                            nowMs = nowMs,
                                            onSetHistoryWindow = { controller.setHistoryWindow(it) },
                                            onSetSearchQuery = { controller.setSearchQuery(it) },
                                            onSetSimplifiedDisplay = { controller.setSimplifiedDisplay(it) },
                                            onSelectSighting = { sighting ->
                                                controller.selectSighting(sighting.id)
                                                detailSightingId = sighting.id
                                            },
                                            onLocateNow = { controller.locateNow() },
                                            onBuildCsv = { controller.buildCsvForSelectedDevice() },
                                            onNotify = { message, isError ->
                                                controller.notifyStatus(message, isError)
                                            },
                                            applyBottomSystemBarInset = useRail,
                                        )

                                        AppTab.TRACKERS -> TrackersScreen(
                                            uiState = uiState,
                                            nowMs = nowMs,
                                            onSelectDeviceForMap = { deviceId ->
                                                controller.selectDevice(deviceId)
                                                activeTab = AppTab.MAP
                                            },
                                            onStartSound = { controller.startSound(it) },
                                            onStopSound = { controller.stopSound(it) },
                                            onSetDeviceTracking = { deviceId, enabled ->
                                                controller.setDeviceTracking(deviceId, enabled)
                                            },
                                            onRefresh = { controller.refreshDevices() },
                                            onCancelOperation = { controller.cancelActiveOperation() },
                                            applyBottomSystemBarInset = useRail,
                                        )

                                        AppTab.SETTINGS -> SettingsScreen(
                                            uiState = uiState,
                                            onSignInWithGoogle = { showingGoogleSignIn = true },
                                            onImportSecretsJson = { controller.importSecretsJson(it) },
                                            onImportError = { controller.notifyStatus(it, isError = true) },
                                            onReconnect = { controller.reconnectGoogle() },
                                            onDisconnect = {
                                                controller.disconnectGoogle()
                                                activeTab = AppTab.MAP
                                            },
                                            onEnterDemo = {
                                                controller.enterDemo()
                                                activeTab = AppTab.MAP
                                            },
                                            onExitDemo = {
                                                controller.exitDemo()
                                                activeTab = AppTab.MAP
                                            },
                                            onSetPollInterval = { controller.setPollIntervalMinutes(it) },
                                            onSetRetentionDays = { controller.setRetentionDays(it) },
                                            onSetMapStyle = { controller.setMapStyle(it) },
                                            onSetMovementAlertsEnabled = { controller.setMovementAlertsEnabled(it) },
                                            onSetMovementSensitivity = { controller.setMovementSensitivity(it) },
                                            onSaveSemanticPlace = { deviceId, label, lat, lon ->
                                                controller.saveSemanticPlace(
                                                    deviceId = deviceId,
                                                    label = label,
                                                    latitude = lat,
                                                    longitude = lon,
                                                )
                                            },
                                            onDeleteSemanticPlace = { controller.deleteSemanticPlace(it) },
                                            onDeleteSelectedHistory = { controller.deleteSelectedDeviceHistory() },
                                            applyBottomSystemBarInset = useRail,
                                        )

                                        AppTab.MAP -> Unit
                                    }
                                }
                            }
                        }
                    }

                    if (useRail) {
                        Scaffold(
                            containerColor = palette.canvas,
                            snackbarHost = {
                                SnackbarHost(
                                    hostState = snackbarHostState,
                                    modifier = Modifier.windowInsetsPadding(
                                        WindowInsets.safeDrawing.only(
                                            WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal,
                                        ),
                                    ),
                                ) { data ->
                                    Snackbar(
                                        snackbarData = data,
                                        shape = RoundedCornerShape(12.dp),
                                        containerColor = palette.surface,
                                        contentColor = palette.ink,
                                        actionColor = palette.accent,
                                        dismissActionContentColor = palette.inkSecondary,
                                    )
                                }
                            },
                            contentWindowInsets = WindowInsets(0, 0, 0, 0),
                        ) { innerPadding ->
                            Row(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .padding(innerPadding),
                            ) {
                                NavigationRail(
                                    containerColor = palette.surface,
                                    contentColor = palette.ink,
                                    header = {
                                        Spacer(modifier = Modifier.height(10.dp))
                                        TagTrailBrandMark(size = 34.dp)
                                        Spacer(modifier = Modifier.height(8.dp))
                                    },
                                    modifier = Modifier
                                        .fillMaxHeight()
                                        .windowInsetsPadding(
                                            WindowInsets.safeDrawing.only(
                                                WindowInsetsSides.Vertical + WindowInsetsSides.Start,
                                            ),
                                        ),
                                ) {
                                    AppTab.entries.forEach { tab ->
                                        val selected = tab == activeTab
                                        NavigationRailItem(
                                            selected = selected,
                                            onClick = { activeTab = tab },
                                            icon = {
                                                Icon(
                                                    imageVector = if (selected) tab.selectedIcon else tab.icon,
                                                    contentDescription = null,
                                                )
                                            },
                                            label = {
                                                Text(
                                                    text = tab.label,
                                                    style = MaterialTheme.typography.labelMedium.copy(
                                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                                                    ),
                                                )
                                            },
                                            colors = NavigationRailItemDefaults.colors(
                                                selectedIconColor = palette.accent,
                                                selectedTextColor = palette.accent,
                                                indicatorColor = palette.accentSoft,
                                                unselectedIconColor = palette.inkMuted,
                                                unselectedTextColor = palette.inkMuted,
                                            ),
                                        )
                                    }
                                }
                                VerticalDivider(thickness = 1.dp, color = palette.border)
                                Box(modifier = Modifier.weight(1f).fillMaxHeight()) {
                                    contentBody(Modifier.fillMaxSize())
                                }
                            }
                        }
                    } else {
                        Scaffold(
                            containerColor = palette.canvas,
                            snackbarHost = {
                                SnackbarHost(
                                    hostState = snackbarHostState,
                                    modifier = Modifier.windowInsetsPadding(
                                        WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal),
                                    ),
                                ) { data ->
                                    Snackbar(
                                        snackbarData = data,
                                        shape = RoundedCornerShape(12.dp),
                                        containerColor = palette.surface,
                                        contentColor = palette.ink,
                                        actionColor = palette.accent,
                                        dismissActionContentColor = palette.inkSecondary,
                                    )
                                }
                            },
                            contentWindowInsets = WindowInsets(0, 0, 0, 0),
                            bottomBar = {
                                Column {
                                    HorizontalDivider(thickness = 1.dp, color = palette.border)
                                    NavigationBar(
                                        containerColor = palette.surface,
                                        contentColor = palette.ink,
                                        tonalElevation = 0.dp,
                                    ) {
                                        AppTab.entries.forEach { tab ->
                                            val selected = tab == activeTab
                                            NavigationBarItem(
                                                selected = selected,
                                                onClick = { activeTab = tab },
                                                icon = {
                                                    Icon(
                                                        imageVector = if (selected) tab.selectedIcon else tab.icon,
                                                        contentDescription = null,
                                                    )
                                                },
                                                label = {
                                                    Text(
                                                        text = tab.label,
                                                        style = MaterialTheme.typography.labelMedium.copy(
                                                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                                                        ),
                                                    )
                                                },
                                                colors = NavigationBarItemDefaults.colors(
                                                    selectedIconColor = palette.accent,
                                                    selectedTextColor = palette.accent,
                                                    indicatorColor = palette.accentSoft,
                                                    unselectedIconColor = palette.inkMuted,
                                                    unselectedTextColor = palette.inkMuted,
                                                ),
                                            )
                                        }
                                    }
                                }
                            },
                        ) { innerPadding ->
                            contentBody(
                                Modifier
                                    .fillMaxSize()
                                    .padding(bottom = innerPadding.calculateBottomPadding()),
                            )
                        }
                    }
                }
            }
        }
    }

    val detailSighting: Sighting? = remember(
        detailSightingId,
        uiState.observations,
        uiState.latestObservation,
        uiState.deviceLatestSightings,
    ) {
        val targetId = detailSightingId ?: return@remember null
        uiState.observations.firstOrNull { it.id == targetId }
            ?: uiState.latestObservation?.takeIf { it.id == targetId }
            ?: uiState.deviceLatestSightings.values.firstOrNull { it.id == targetId }
    }

    if (detailSighting != null) {
        val detailDevice = uiState.devices.firstOrNull { it.id == detailSighting.deviceId }
            ?: uiState.selectedDevice
        SightingDetailSheet(
            sighting = detailSighting,
            device = detailDevice,
            latestObservationId = uiState.latestObservation?.id,
            semanticPlaces = uiState.semanticPlaces,
            nowMs = nowMs,
            onDismiss = { detailSightingId = null },
            onFocusOnMap = {
                controller.selectSighting(detailSighting.id)
                mapFocusToken += 1
                activeTab = AppTab.MAP
            },
            onMapSemanticPlace = { label, existing ->
                mapperRequest = SemanticMapperRequest(
                    deviceId = existing?.deviceId ?: detailSighting.deviceId,
                    label = label,
                    existing = existing,
                )
            },
            onOpenMapsError = { msg -> controller.notifyStatus(msg, isError = true) },
        )
    }

    mapperRequest?.let { req ->
        val deviceIdOption = req.deviceId ?: uiState.selectedDeviceId
        val deviceNameOption = deviceIdOption?.let { id ->
            uiState.devices.firstOrNull { it.id == id }?.name
        }
        SemanticPlaceDialog(
            initialLabel = req.label,
            initialLatitude = req.existing?.latitude,
            initialLongitude = req.existing?.longitude,
            initialDeviceId = req.existing?.deviceId ?: req.deviceId,
            availableDeviceId = deviceIdOption,
            availableDeviceName = deviceNameOption,
            isEditing = req.existing != null,
            scopeHint = "Assign approximate coordinates to “${req.label}” without changing raw reports.",
            onDismiss = { mapperRequest = null },
            onSave = { deviceId, label, lat, lon ->
                controller.saveSemanticPlace(
                    deviceId = deviceId,
                    label = label,
                    latitude = lat,
                    longitude = lon,
                )
                mapperRequest = null
            },
        )
    }
}
