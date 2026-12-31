package com.tagtrail.ui.trackers

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Devices
import androidx.compose.material.icons.outlined.VolumeUp
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tagtrail.core.ConnectionState
import com.tagtrail.core.Formatters
import com.tagtrail.core.Sighting
import com.tagtrail.core.TagTrailUiState
import com.tagtrail.core.TrackerDevice
import com.tagtrail.ui.components.EmptyStateCard
import com.tagtrail.ui.components.StageProgressBanner
import com.tagtrail.ui.components.TrackerGlyph
import com.tagtrail.ui.components.calmSwitchColors
import com.tagtrail.ui.theme.TagTrailThemeTokens

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TrackersScreen(
    uiState: TagTrailUiState,
    nowMs: Long,
    onSelectDeviceForMap: (String) -> Unit,
    onStartSound: (String) -> Unit,
    onStopSound: (String) -> Unit,
    onSetDeviceTracking: (deviceId: String, enabled: Boolean) -> Unit,
    onRefresh: () -> Unit,
    onCancelOperation: () -> Unit,
    modifier: Modifier = Modifier,
    applyBottomSystemBarInset: Boolean = false,
) {
    val palette = TagTrailThemeTokens.palette
    val bottomSafePadding = if (applyBottomSystemBarInset) {
        WindowInsets.safeDrawing.asPaddingValues().calculateBottomPadding()
    } else {
        0.dp
    }
    val canConnectionPoll = !uiState.isBusy &&
        uiState.connectionState != ConnectionState.LOADING &&
        uiState.connectionState != ConnectionState.DISCONNECTED &&
        uiState.connectionState != ConnectionState.AUTHENTICATION_REQUIRED &&
        uiState.connectionState != ConnectionState.CREDENTIALS_LOCKED &&
        uiState.connectionState != ConnectionState.POLLING
    val canControlSound = uiState.soundBusyDeviceId == null &&
        uiState.connectionState != ConnectionState.LOADING &&
        uiState.connectionState != ConnectionState.DISCONNECTED &&
        uiState.connectionState != ConnectionState.AUTHENTICATION_REQUIRED &&
        uiState.connectionState != ConnectionState.CREDENTIALS_LOCKED

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.canvas)
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)),
    ) {
        TopAppBar(
            colors = TopAppBarDefaults.topAppBarColors(
                containerColor = palette.surface,
                titleContentColor = palette.ink,
                actionIconContentColor = palette.inkSecondary,
            ),
            title = {
                Column {
                    Text(
                        text = "Trackers",
                        style = MaterialTheme.typography.titleLarge,
                    )
                    val mode = if (uiState.isDemoMode) "Demo Mode" else "Google Find Hub"
                    Text(
                        text = "${uiState.devices.size} discovered · $mode",
                        style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                        color = palette.inkMuted,
                    )
                }
            },
            actions = {
                IconButton(
                    onClick = onRefresh,
                    enabled = canConnectionPoll,
                    modifier = Modifier.size(48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Refresh,
                        contentDescription = "Refresh trackers",
                    )
                }
            },
        )
        HorizontalDivider(thickness = 1.dp, color = palette.border)

        LazyColumn(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
            contentPadding = PaddingValues(
                start = 16.dp,
                end = 16.dp,
                top = 14.dp,
                bottom = 14.dp + bottomSafePadding,
            ),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (uiState.isBusy) {
                item(key = "stage_banner") {
                    StageProgressBanner(
                        visible = true,
                        message = uiState.pollStageMessage ?: "Refreshing trackers…",
                        onCancel = onCancelOperation,
                    )
                }
            }

            if (uiState.devices.isEmpty()) {
                item(key = "empty_devices") {
                    EmptyStateCard(
                        icon = Icons.Outlined.Devices,
                        title = "No trackers discovered yet",
                        body = "Refresh to fetch devices from Google Find Hub, or switch accounts in Settings.",
                        primaryActionLabel = if (uiState.isBusy) "Refreshing…" else "Refresh",
                        primaryActionEnabled = canConnectionPoll,
                        onPrimaryAction = onRefresh,
                    )
                }
            } else {
                items(
                    items = uiState.devices,
                    key = { it.id },
                ) { device ->
                    val isRinging = uiState.ringingDeviceId == device.id
                    val isSoundBusy = uiState.soundBusyDeviceId == device.id
                    TrackerRow(
                        device = device,
                        latestSighting = uiState.deviceLatestSightings[device.id],
                        selected = device.id == uiState.selectedDeviceId,
                        isRinging = isRinging,
                        isSoundBusy = isSoundBusy,
                        canToggleSound = canControlSound,
                        nowMs = nowMs,
                        onOpenMap = { onSelectDeviceForMap(device.id) },
                        onToggleSound = {
                            if (isRinging) onStopSound(device.id) else onStartSound(device.id)
                        },
                        onToggleTracking = { enabled -> onSetDeviceTracking(device.id, enabled) },
                    )
                }

                item(key = "pacing_note") {
                    Text(
                        text = "Auto-poll checks enabled trackers sequentially with cooldown pacing.",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.inkMuted,
                        modifier = Modifier.padding(horizontal = 4.dp, vertical = 4.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun TrackerRow(
    device: TrackerDevice,
    latestSighting: Sighting?,
    selected: Boolean,
    isRinging: Boolean,
    isSoundBusy: Boolean,
    canToggleSound: Boolean,
    nowMs: Long,
    onOpenMap: () -> Unit,
    onToggleSound: () -> Unit,
    onToggleTracking: (Boolean) -> Unit,
) {
    val palette = TagTrailThemeTokens.palette
    val lastSeenMs = latestSighting?.effectiveTimeMs ?: device.lastIngestionMs ?: device.lastSuccessMs
    val snippet = when {
        !latestSighting?.semanticLabel.isNullOrBlank() -> latestSighting?.semanticLabel.orEmpty()
        latestSighting?.latitude != null && latestSighting.longitude != null ->
            Formatters.coordinates(latestSighting.latitude, latestSighting.longitude)
        else -> "No sightings yet"
    }

    Surface(
        onClick = onOpenMap,
        modifier = Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.large,
        color = if (selected) palette.accentSoft.copy(alpha = 0.4f) else palette.surface,
        border = BorderStroke(
            width = 1.dp,
            color = if (selected) palette.accent.copy(alpha = 0.45f) else palette.border,
        ),
        tonalElevation = 0.dp,
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 72.dp)
                .padding(start = 14.dp, end = 12.dp, top = 12.dp, bottom = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            TrackerGlyph(
                deviceName = device.name,
                active = device.trackingEnabled || selected,
                size = 40.dp,
            )

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    text = device.name,
                    style = MaterialTheme.typography.titleMedium,
                    color = palette.ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = if (isRinging) "Playing sound…" else snippet,
                    style = MaterialTheme.typography.bodySmall.copy(
                        fontFeatureSettings = if (isRinging || !latestSighting?.semanticLabel.isNullOrBlank()) null else "tnum",
                    ),
                    color = if (isRinging) palette.accent else palette.inkSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (lastSeenMs != null) {
                    val lastSeenText = if (latestSighting != null) {
                        Formatters.reportRelativeTime(latestSighting, nowMs)
                    } else {
                        Formatters.relativeTime(lastSeenMs, nowMs)
                    }
                    Text(
                        text = lastSeenText,
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = palette.inkMuted,
                        maxLines = 1,
                    )
                }
            }

            val soundContainer = if (isRinging) palette.accent else palette.accentSoft
            val soundTint = if (isRinging) palette.onAccent else palette.accent
            FilledTonalIconButton(
                onClick = onToggleSound,
                enabled = canToggleSound && !isSoundBusy,
                modifier = Modifier.size(48.dp),
                colors = IconButtonDefaults.filledTonalIconButtonColors(
                    containerColor = soundContainer,
                    contentColor = soundTint,
                    disabledContainerColor = palette.surfaceSubtle,
                    disabledContentColor = palette.inkMuted,
                ),
            ) {
                if (isSoundBusy) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(18.dp),
                        strokeWidth = 2.dp,
                        color = soundTint,
                    )
                } else {
                    Icon(
                        imageVector = if (isRinging) Icons.Rounded.Stop else Icons.Outlined.VolumeUp,
                        contentDescription = if (isRinging) {
                            "Stop sound on ${device.name}"
                        } else {
                            "Play sound on ${device.name}"
                        },
                        modifier = Modifier.size(20.dp),
                    )
                }
            }

            Switch(
                checked = device.trackingEnabled,
                onCheckedChange = onToggleTracking,
                colors = calmSwitchColors(),
                modifier = Modifier.semantics {
                    contentDescription = "Auto-poll ${device.name}"
                },
            )
        }
    }
}
