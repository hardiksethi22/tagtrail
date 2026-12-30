package com.tagtrail.ui.settings

import android.Manifest
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Place
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tagtrail.core.Formatters
import com.tagtrail.core.MapStyleOption
import com.tagtrail.core.MovementSensitivity
import com.tagtrail.core.SemanticPlace
import com.tagtrail.core.TagTrailUiState
import com.tagtrail.data.MovementNotifier
import com.tagtrail.ui.components.CalmFilterChip
import com.tagtrail.ui.components.ConnectionBadge
import com.tagtrail.ui.components.SemanticPlaceDialog
import com.tagtrail.ui.components.calmSwitchColors
import com.tagtrail.ui.components.readBoundedUtf8Text
import com.tagtrail.ui.theme.TagTrailThemeTokens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val POLL_INTERVAL_OPTIONS = listOf(
    0 to "Off",
    5 to "5m",
    15 to "15m",
    30 to "30m",
    60 to "60m",
)

private val RETENTION_OPTIONS = listOf(
    30 to "30d",
    90 to "90d",
    365 to "365d",
    0 to "Forever",
)

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(
    uiState: TagTrailUiState,
    onSignInWithGoogle: () -> Unit,
    onImportSecretsJson: (String) -> Unit,
    onImportError: (String) -> Unit,
    onReconnect: () -> Unit,
    onDisconnect: () -> Unit,
    onEnterDemo: () -> Unit,
    onExitDemo: () -> Unit,
    onSetPollInterval: (Int) -> Unit,
    onSetRetentionDays: (Int) -> Unit,
    onSetMapStyle: (MapStyleOption) -> Unit,
    onSetMovementAlertsEnabled: (Boolean) -> Unit,
    onSetMovementSensitivity: (MovementSensitivity) -> Unit,
    onSaveSemanticPlace: (deviceId: String?, label: String, latitude: Double, longitude: Double) -> Unit,
    onDeleteSemanticPlace: (String) -> Unit,
    onDeleteSelectedHistory: () -> Unit,
    modifier: Modifier = Modifier,
    applyBottomSystemBarInset: Boolean = false,
) {
    val palette = TagTrailThemeTokens.palette
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val bottomSafePadding = if (applyBottomSystemBarInset) {
        WindowInsets.safeDrawing.asPaddingValues().calculateBottomPadding()
    } else {
        0.dp
    }

    var showDisconnectDialog by remember { mutableStateOf(false) }
    var showDeleteHistoryDialog by remember { mutableStateOf(false) }
    var pendingRetentionDays by remember { mutableStateOf<Int?>(null) }
    var showAddPlaceDialog by remember { mutableStateOf(false) }
    var editingPlace by remember { mutableStateOf<SemanticPlace?>(null) }

    val notificationPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            onSetMovementAlertsEnabled(true)
        } else {
            onSetMovementAlertsEnabled(false)
            onImportError("Notification permission is required for movement alerts.")
        }
    }

    val secretsPicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    readBoundedUtf8Text(context.contentResolver, uri)
                }
            }
            result
                .onSuccess { onImportSecretsJson(it) }
                .onFailure { onImportError(it.message ?: "Failed to read secrets.json.") }
        }
    }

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
            ),
            title = {
                Text(
                    text = "Settings",
                    style = MaterialTheme.typography.titleLarge,
                )
            },
            actions = {
                ConnectionBadge(
                    state = uiState.connectionState,
                    modifier = Modifier.padding(end = 16.dp),
                )
            },
        )
        HorizontalDivider(color = palette.border)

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
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            // Account
            item(key = "section_account") {
                SettingsSectionCard(title = "Account") {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text(
                                text = if (uiState.isDemoMode) {
                                    "Demo Mode"
                                } else {
                                    uiState.accountEmail?.takeIf { it.isNotBlank() } ?: "Google Find Hub"
                                },
                                style = MaterialTheme.typography.titleSmall,
                                color = palette.ink,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = if (uiState.isDemoMode) {
                                    "Synthetic offline workspace — never contacts Google."
                                } else if (uiState.onboardingComplete) {
                                    "Tokens are protected by Android Keystore."
                                } else {
                                    "No Google account connected yet."
                                },
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.inkSecondary,
                            )
                        }
                    }

                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = onSignInWithGoogle,
                            shape = RoundedCornerShape(10.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = palette.accent,
                                contentColor = palette.onAccent,
                            ),
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) {
                            Text("Sign in with Google")
                        }
                        FilledTonalButton(
                            onClick = { secretsPicker.launch(arrayOf("application/json", "text/plain", "*/*")) },
                            shape = RoundedCornerShape(10.dp),
                            border = BorderStroke(1.dp, palette.accent.copy(alpha = 0.35f)),
                            colors = ButtonDefaults.filledTonalButtonColors(
                                containerColor = palette.accentSoft,
                                contentColor = palette.accent,
                            ),
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.UploadFile,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Import secrets.json")
                        }
                        if (!uiState.isDemoMode && uiState.onboardingComplete) {
                            OutlinedButton(
                                onClick = onReconnect,
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                                modifier = Modifier.heightIn(min = 48.dp),
                                border = BorderStroke(1.dp, palette.border),
                            ) {
                                Text("Reconnect")
                            }
                        }
                        if (uiState.isDemoMode) {
                            OutlinedButton(
                                onClick = onExitDemo,
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                                modifier = Modifier.heightIn(min = 48.dp),
                                border = BorderStroke(1.dp, palette.border),
                            ) {
                                Text("Exit Demo")
                            }
                        } else {
                            OutlinedButton(
                                onClick = onEnterDemo,
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                                modifier = Modifier.heightIn(min = 48.dp),
                                border = BorderStroke(1.dp, palette.border),
                            ) {
                                Text("Explore Demo")
                            }
                        }
                    }

                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = palette.surfaceSubtle,
                        border = BorderStroke(1.dp, palette.border),
                        tonalElevation = 0.dp,
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Info,
                                contentDescription = null,
                                tint = palette.inkMuted,
                                modifier = Modifier
                                    .padding(top = 1.dp)
                                    .size(16.dp),
                            )
                            Text(
                                text = "In-app sign-in uses an embedded WebView (password/2FA only). For passkeys, sign in on macOS and import secrets.json.",
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.inkSecondary,
                            )
                        }
                    }

                    if (!uiState.isDemoMode && uiState.onboardingComplete) {
                        TextButton(
                            onClick = { showDisconnectDialog = true },
                            colors = ButtonDefaults.textButtonColors(contentColor = palette.statusError),
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) {
                            Text("Disconnect Google account")
                        }
                    }
                }
            }

            // Polling & History
            item(key = "section_polling") {
                SettingsSectionCard(title = "Polling & History") {
                    Text(
                        text = "Polling interval",
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.ink,
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        POLL_INTERVAL_OPTIONS.forEach { (minutes, label) ->
                            CalmFilterChip(
                                selected = uiState.pollIntervalMinutes == minutes,
                                onClick = { onSetPollInterval(minutes) },
                                label = label,
                                tabularNums = minutes > 0,
                            )
                        }
                    }

                    HorizontalDivider(thickness = 1.dp, color = palette.border)

                    Text(
                        text = "History retention",
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.ink,
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        RETENTION_OPTIONS.forEach { (days, label) ->
                            CalmFilterChip(
                                selected = uiState.retentionDays == days,
                                onClick = {
                                    if (days == uiState.retentionDays) return@CalmFilterChip
                                    val isShortening = days != 0 && (uiState.retentionDays == 0 || days < uiState.retentionDays)
                                    if (isShortening) {
                                        pendingRetentionDays = days
                                    } else {
                                        onSetRetentionDays(days)
                                    }
                                },
                                label = label,
                                tabularNums = days > 0,
                            )
                        }
                    }
                    Text(
                        text = "Automatic polling checks only enabled trackers sequentially with cooldown pacing.",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.inkMuted,
                    )
                }
            }

            // Movement Alerts
            item(key = "section_movement_alerts") {
                val toggleAlerts: (Boolean) -> Unit = { enable ->
                    if (enable && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                        !MovementNotifier.hasPermission(context)
                    ) {
                        notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                    } else {
                        onSetMovementAlertsEnabled(enable)
                    }
                }
                SettingsSectionCard(title = "Movement Alerts") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clickable { toggleAlerts(!uiState.movementAlertsEnabled) },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text(
                                text = "Notify on continuous movement",
                                style = MaterialTheme.typography.labelLarge,
                                color = palette.ink,
                            )
                            Text(
                                text = "Checks auto-polled trackers after foreground and background updates.",
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.inkSecondary,
                            )
                        }
                        Switch(
                            checked = uiState.movementAlertsEnabled,
                            onCheckedChange = toggleAlerts,
                            colors = calmSwitchColors(),
                            modifier = Modifier.semantics {
                                contentDescription = "Movement alerts"
                            },
                        )
                    }

                    Text(
                        text = "Sensitivity",
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.ink,
                    )
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        MovementSensitivity.entries.forEachIndexed { index, option ->
                            val selected = uiState.movementSensitivity == option
                            SegmentedButton(
                                selected = selected,
                                onClick = { onSetMovementSensitivity(option) },
                                enabled = uiState.movementAlertsEnabled,
                                shape = SegmentedButtonDefaults.itemShape(
                                    index = index,
                                    count = MovementSensitivity.entries.size,
                                ),
                                colors = SegmentedButtonDefaults.colors(
                                    activeContainerColor = palette.accentSoft,
                                    activeContentColor = palette.accent,
                                    activeBorderColor = palette.accent.copy(alpha = 0.45f),
                                    inactiveContainerColor = palette.surface,
                                    inactiveContentColor = palette.inkSecondary,
                                    inactiveBorderColor = palette.border,
                                    disabledActiveContainerColor = palette.surfaceSubtle,
                                    disabledActiveContentColor = palette.inkMuted,
                                    disabledActiveBorderColor = palette.border,
                                    disabledInactiveContainerColor = palette.surface,
                                    disabledInactiveContentColor = palette.inkMuted,
                                    disabledInactiveBorderColor = palette.border,
                                ),
                                modifier = Modifier.heightIn(min = 48.dp),
                                label = {
                                    Text(
                                        text = option.label,
                                        style = MaterialTheme.typography.labelLarge,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                },
                            )
                        }
                    }
                    val activeSensitivity = uiState.movementSensitivity
                    Text(
                        text = "${activeSensitivity.minStepMeters.toInt()} m steps or ${activeSensitivity.minSingleJumpMeters.toInt()} m jump within 1h · 15m cooldown.",
                        style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                        color = palette.inkMuted,
                    )
                }
            }

            // Appearance
            item(key = "section_appearance") {
                SettingsSectionCard(title = "Appearance") {
                    Text(
                        text = "Map and theme style",
                        style = MaterialTheme.typography.labelLarge,
                        color = palette.ink,
                    )
                    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                        MapStyleOption.entries.forEachIndexed { index, option ->
                            val selected = uiState.mapStyle == option
                            SegmentedButton(
                                selected = selected,
                                onClick = { onSetMapStyle(option) },
                                shape = SegmentedButtonDefaults.itemShape(
                                    index = index,
                                    count = MapStyleOption.entries.size,
                                ),
                                colors = SegmentedButtonDefaults.colors(
                                    activeContainerColor = palette.accentSoft,
                                    activeContentColor = palette.accent,
                                    activeBorderColor = palette.accent.copy(alpha = 0.45f),
                                    inactiveContainerColor = palette.surface,
                                    inactiveContentColor = palette.inkSecondary,
                                    inactiveBorderColor = palette.border,
                                ),
                                modifier = Modifier.heightIn(min = 48.dp),
                                label = {
                                    Text(
                                        text = option.label,
                                        style = MaterialTheme.typography.labelLarge,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                },
                            )
                        }
                    }
                }
            }

            // Semantic Places
            item(key = "section_places") {
                SettingsSectionCard(title = "Semantic Places") {
                    Text(
                        text = "Map semantic labels like Home or Office to approximate coordinates for map context without changing raw reports.",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.inkSecondary,
                    )

                    if (uiState.semanticPlaces.isEmpty()) {
                        Text(
                            text = "No mapped places saved yet.",
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.inkMuted,
                        )
                    } else {
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            uiState.semanticPlaces.forEachIndexed { index, place ->
                                if (index > 0) {
                                    HorizontalDivider(thickness = 1.dp, color = palette.border)
                                }
                                val scopeLabel = if (place.deviceId == null) {
                                    "All trackers"
                                } else {
                                    uiState.devices.firstOrNull { it.id == place.deviceId }?.name
                                        ?: "Single tracker"
                                }
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .heightIn(min = 56.dp)
                                        .padding(vertical = 4.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Surface(
                                        shape = CircleShape,
                                        color = palette.warningBadgeFill,
                                        border = BorderStroke(1.dp, palette.warningBadgeBorder),
                                        tonalElevation = 0.dp,
                                    ) {
                                        Box(
                                            modifier = Modifier.size(32.dp),
                                            contentAlignment = Alignment.Center,
                                        ) {
                                            Icon(
                                                imageVector = Icons.Outlined.Place,
                                                contentDescription = null,
                                                tint = palette.warningBadgeInk,
                                                modifier = Modifier.size(16.dp),
                                            )
                                        }
                                    }
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = place.label,
                                            style = MaterialTheme.typography.bodyMedium,
                                            color = palette.ink,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            text = "${Formatters.coordinates(place.latitude, place.longitude)} · $scopeLabel",
                                            style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                                            color = palette.inkMuted,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                    IconButton(
                                        onClick = { editingPlace = place },
                                        modifier = Modifier.size(48.dp),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Outlined.Edit,
                                            contentDescription = "Edit ${place.label}",
                                            tint = palette.inkSecondary,
                                        )
                                    }
                                    IconButton(
                                        onClick = { onDeleteSemanticPlace(place.id) },
                                        modifier = Modifier.size(48.dp),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Outlined.DeleteOutline,
                                            contentDescription = "Delete ${place.label}",
                                            tint = palette.statusError,
                                        )
                                    }
                                }
                            }
                        }
                    }

                    OutlinedButton(
                        onClick = { showAddPlaceDialog = true },
                        shape = RoundedCornerShape(10.dp),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                        modifier = Modifier.heightIn(min = 48.dp),
                        border = BorderStroke(1.dp, palette.border),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Add,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(modifier = Modifier.width(6.dp))
                        Text("Add Place")
                    }
                }
            }

            // Privacy & Data
            item(key = "section_privacy") {
                SettingsSectionCard(title = "Privacy & Data") {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        PrivacyBullet("Google Find Hub uses an unofficial protocol; availability depends on Google's service.")
                        PrivacyBullet("Sighting history is stored locally in Room SQLite and is not app-encrypted.")
                        PrivacyBullet("Auth tokens and decryption keys are protected with Android Keystore.")
                        PrivacyBullet("Map tiles load from CARTO basemaps without API keys or tracking.")
                    }

                    val canDeleteHistory = uiState.selectedDevice != null
                    OutlinedButton(
                        onClick = { showDeleteHistoryDialog = true },
                        enabled = canDeleteHistory,
                        shape = RoundedCornerShape(10.dp),
                        colors = ButtonDefaults.outlinedButtonColors(
                            contentColor = palette.statusError,
                            disabledContentColor = palette.inkMuted,
                        ),
                        border = BorderStroke(
                            1.dp,
                            if (canDeleteHistory) palette.statusError.copy(alpha = 0.4f) else palette.border,
                        ),
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.DeleteOutline,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                        Text("Delete Tracker History")
                    }
                }
            }

            // About
            item(key = "section_about") {
                SettingsSectionCard(title = "About") {
                    Text(
                        text = "TagTrail for Android",
                        style = MaterialTheme.typography.titleSmall,
                        color = palette.ink,
                    )
                    Text(
                        text = "Built on concepts and protocol interoperability from GoogleFindMyTools (GNU GPLv3). Use only with trackers you are authorized to locate.",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.inkSecondary,
                    )
                }
                Spacer(modifier = Modifier.size(12.dp))
            }
        }
    }

    if (showDisconnectDialog) {
        AlertDialog(
            onDismissRequest = { showDisconnectDialog = false },
            containerColor = palette.surface,
            titleContentColor = palette.ink,
            textContentColor = palette.inkSecondary,
            tonalElevation = 0.dp,
            title = { Text("Disconnect Google account?") },
            text = {
                Text(
                    "Saved Google tokens will be removed from Android Keystore. Local sighting history stays on this device until you delete it.",
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        showDisconnectDialog = false
                        onDisconnect()
                    },
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = palette.statusError,
                        contentColor = palette.onStatusError,
                    ),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text("Disconnect")
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { showDisconnectDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text("Cancel")
                }
            },
        )
    }

    if (showDeleteHistoryDialog) {
        val name = uiState.selectedDevice?.name ?: "this tracker"
        AlertDialog(
            onDismissRequest = { showDeleteHistoryDialog = false },
            containerColor = palette.surface,
            titleContentColor = palette.ink,
            textContentColor = palette.inkSecondary,
            tonalElevation = 0.dp,
            title = { Text("Delete history for $name?") },
            text = {
                Text(
                    "This permanently removes all locally saved sightings for $name. Your Google credentials remain unchanged.",
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        showDeleteHistoryDialog = false
                        onDeleteSelectedHistory()
                    },
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = palette.statusError,
                        contentColor = palette.onStatusError,
                    ),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text("Delete History")
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { showDeleteHistoryDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text("Cancel")
                }
            },
        )
    }

    pendingRetentionDays?.let { days ->
        AlertDialog(
            onDismissRequest = { pendingRetentionDays = null },
            containerColor = palette.surface,
            titleContentColor = palette.ink,
            textContentColor = palette.inkSecondary,
            tonalElevation = 0.dp,
            title = { Text("Shorten history retention?") },
            text = {
                Text(
                    "Keeping only the last $days days permanently prunes older sightings from local storage.",
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        pendingRetentionDays = null
                        onSetRetentionDays(days)
                    },
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = palette.statusError,
                        contentColor = palette.onStatusError,
                    ),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text("Apply")
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { pendingRetentionDays = null },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text("Cancel")
                }
            },
        )
    }

    if (showAddPlaceDialog) {
        SemanticPlaceDialog(
            initialDeviceId = null,
            availableDeviceId = uiState.selectedDeviceId,
            availableDeviceName = uiState.selectedDevice?.name,
            onDismiss = { showAddPlaceDialog = false },
            onSave = { deviceId, label, lat, lon ->
                showAddPlaceDialog = false
                onSaveSemanticPlace(deviceId, label, lat, lon)
            },
        )
    }

    editingPlace?.let { place ->
        val deviceIdOption = place.deviceId ?: uiState.selectedDeviceId
        val deviceNameOption = deviceIdOption?.let { id ->
            uiState.devices.firstOrNull { it.id == id }?.name
        }
        SemanticPlaceDialog(
            initialLabel = place.label,
            initialLatitude = place.latitude,
            initialLongitude = place.longitude,
            initialDeviceId = place.deviceId,
            availableDeviceId = deviceIdOption,
            availableDeviceName = deviceNameOption,
            isEditing = true,
            onDismiss = { editingPlace = null },
            onSave = { deviceId, label, lat, lon ->
                editingPlace = null
                onSaveSemanticPlace(deviceId, label, lat, lon)
            },
        )
    }
}

@Composable
private fun PrivacyBullet(text: String) {
    val palette = TagTrailThemeTokens.palette
    Row(
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Surface(
            modifier = Modifier
                .padding(top = 7.dp)
                .size(5.dp),
            shape = CircleShape,
            color = palette.inkMuted,
            content = {},
        )
        Text(
            text = text,
            style = MaterialTheme.typography.bodySmall,
            color = palette.inkSecondary,
            modifier = Modifier.weight(1f),
        )
    }
}

@Composable
private fun SettingsSectionCard(
    title: String,
    content: @Composable ColumnScope.() -> Unit,
) {
    val palette = TagTrailThemeTokens.palette
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.large,
        color = palette.surface,
        border = BorderStroke(1.dp, palette.border),
        tonalElevation = 0.dp,
    ) {
        Column(
            modifier = Modifier.padding(18.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                color = palette.ink,
            )
            content()
        }
    }
}
