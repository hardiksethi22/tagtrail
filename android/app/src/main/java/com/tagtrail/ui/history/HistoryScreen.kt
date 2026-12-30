package com.tagtrail.ui.history

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.FormatListBulleted
import androidx.compose.material.icons.outlined.Layers
import androidx.compose.material.icons.outlined.LocationOff
import androidx.compose.material.icons.outlined.Place
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.SearchOff
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tagtrail.core.Formatters
import com.tagtrail.core.HistoryWindow
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingGroup
import com.tagtrail.core.SightingKind
import com.tagtrail.core.TagTrailUiState
import com.tagtrail.ui.components.CalmFilterChip
import com.tagtrail.ui.components.EmptyStateCard
import com.tagtrail.ui.components.calmTextFieldColors
import com.tagtrail.ui.theme.TagTrailThemeTokens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HistoryScreen(
    uiState: TagTrailUiState,
    nowMs: Long,
    onSetHistoryWindow: (HistoryWindow) -> Unit,
    onSetSearchQuery: (String) -> Unit,
    onSetSimplifiedDisplay: (Boolean) -> Unit,
    onSelectSighting: (Sighting) -> Unit,
    onLocateNow: () -> Unit,
    onBuildCsv: suspend () -> Result<Pair<String, String>>,
    onNotify: (message: String, isError: Boolean) -> Unit,
    modifier: Modifier = Modifier,
    applyBottomSystemBarInset: Boolean = false,
) {
    val palette = TagTrailThemeTokens.palette
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var awaitingCsvExport by rememberSaveable { mutableStateOf(false) }

    val csvExporter = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("text/csv"),
    ) { uri: Uri? ->
        val wasAwaiting = awaitingCsvExport
        awaitingCsvExport = false
        if (uri == null || !wasAwaiting) return@rememberLauncherForActivityResult
        scope.launch {
            val writeResult = onBuildCsv().mapCatching { (_, csv) ->
                withContext(Dispatchers.IO) {
                    context.contentResolver.openOutputStream(uri)?.use { stream ->
                        stream.write(csv.toByteArray(Charsets.UTF_8))
                    } ?: error("Could not write CSV file.")
                }
            }
            writeResult
                .onSuccess { onNotify("Exported sighting history to CSV.", false) }
                .onFailure { err -> onNotify(err.message ?: "CSV export failed.", true) }
        }
    }

    val hasAnySightingsForDevice = uiState.selectedDevice != null && (
        uiState.observations.isNotEmpty() ||
            uiState.latestObservation != null ||
            uiState.deviceLatestSightings[uiState.selectedDeviceId] != null
        )
    val bottomSafePadding = if (applyBottomSystemBarInset) {
        WindowInsets.safeDrawing.asPaddingValues().calculateBottomPadding()
    } else {
        0.dp
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(palette.canvas)
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
            .imePadding(),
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
                        text = "History",
                        style = MaterialTheme.typography.titleLarge,
                    )
                    val subtitle = uiState.selectedDevice?.let { device ->
                        if (uiState.observations.isNotEmpty()) {
                            "${device.name} · ${uiState.observations.size} in ${uiState.historyWindow.label}"
                        } else {
                            device.name
                        }
                    } ?: "No tracker selected"
                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                        color = palette.inkMuted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            },
            actions = {
                IconButton(
                    onClick = { onSetSimplifiedDisplay(!uiState.simplifiedDisplay) },
                    modifier = Modifier.size(48.dp),
                ) {
                    Icon(
                        imageVector = if (uiState.simplifiedDisplay) {
                            Icons.Outlined.Layers
                        } else {
                            Icons.Outlined.FormatListBulleted
                        },
                        contentDescription = if (uiState.simplifiedDisplay) {
                            "Showing grouped sightings. Tap for raw list."
                        } else {
                            "Showing raw sightings. Tap to group nearby points."
                        },
                        tint = if (uiState.simplifiedDisplay) palette.accent else palette.inkSecondary,
                    )
                }
                IconButton(
                    onClick = {
                        scope.launch {
                            onBuildCsv()
                                .onSuccess { (fileName, _) ->
                                    awaitingCsvExport = true
                                    csvExporter.launch(fileName)
                                }
                                .onFailure { err ->
                                    awaitingCsvExport = false
                                    onNotify(err.message ?: "Could not prepare CSV export.", true)
                                }
                        }
                    },
                    enabled = hasAnySightingsForDevice,
                    modifier = Modifier.size(48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Download,
                        contentDescription = "Export CSV",
                    )
                }
            },
        )

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(palette.surface)
                .padding(bottom = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            LazyRow(
                contentPadding = PaddingValues(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(HistoryWindow.entries, key = { it.name }) { window ->
                    CalmFilterChip(
                        selected = window == uiState.historyWindow,
                        onClick = { onSetHistoryWindow(window) },
                        label = window.label,
                        tabularNums = true,
                    )
                }
            }

            OutlinedTextField(
                value = uiState.searchQuery,
                onValueChange = onSetSearchQuery,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp)
                    .padding(horizontal = 16.dp),
                placeholder = { Text("Search places or coordinates") },
                textStyle = MaterialTheme.typography.bodyMedium,
                leadingIcon = {
                    Icon(
                        imageVector = Icons.Outlined.Search,
                        contentDescription = null,
                        tint = palette.inkMuted,
                    )
                },
                trailingIcon = {
                    if (uiState.searchQuery.isNotEmpty()) {
                        IconButton(
                            onClick = { onSetSearchQuery("") },
                            modifier = Modifier.size(48.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Close,
                                contentDescription = "Clear search",
                                tint = palette.inkMuted,
                            )
                        }
                    }
                },
                singleLine = true,
                shape = RoundedCornerShape(12.dp),
                colors = calmTextFieldColors(),
            )
        }

        HorizontalDivider(thickness = 1.dp, color = palette.border)

        val groups = uiState.filteredGroups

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
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            when {
                uiState.observations.isEmpty() && uiState.latestObservation != null -> {
                    item(key = "empty_window") {
                        val latest = uiState.latestObservation!!
                        val canShow24h = uiState.historyWindow == HistoryWindow.ONE_HOUR
                        EmptyStateCard(
                            icon = Icons.Outlined.Schedule,
                            iconTint = palette.statusWarning,
                            title = "No sightings in ${uiState.historyWindow.label}",
                            body = "Latest recorded report was ${Formatters.relativeTime(latest.effectiveTimeMs, nowMs)}. Expand the time window to view older history.",
                            primaryActionLabel = if (canShow24h) "Show 24h" else "Show All",
                            onPrimaryAction = {
                                onSetHistoryWindow(if (canShow24h) HistoryWindow.TWENTY_FOUR_HOURS else HistoryWindow.ALL)
                            },
                            secondaryActionLabel = if (canShow24h) "Show All" else null,
                            onSecondaryAction = if (canShow24h) {
                                { onSetHistoryWindow(HistoryWindow.ALL) }
                            } else {
                                null
                            },
                        )
                    }
                }

                uiState.observations.isEmpty() -> {
                    item(key = "empty_none") {
                        val locateLabel = when {
                            uiState.isBusy -> "Locating…"
                            uiState.cooldownRemainingSeconds > 0 -> "Wait ${uiState.cooldownRemainingSeconds}s"
                            else -> "Locate Now"
                        }
                        EmptyStateCard(
                            icon = Icons.Outlined.LocationOff,
                            title = "No sightings recorded yet",
                            body = "Tap Locate Now to query Google Find Hub for your tracker's latest position.",
                            primaryActionLabel = locateLabel,
                            primaryActionEnabled = uiState.canPollNow,
                            onPrimaryAction = onLocateNow,
                        )
                    }
                }

                groups.isEmpty() -> {
                    item(key = "empty_search") {
                        EmptyStateCard(
                            icon = Icons.Outlined.SearchOff,
                            title = "No matching sightings",
                            body = "Nothing in ${uiState.historyWindow.label} matched “${uiState.searchQuery}”.",
                            primaryActionLabel = "Clear Search",
                            onPrimaryAction = { onSetSearchQuery("") },
                        )
                    }
                }

                else -> {
                    itemsIndexed(
                        items = groups,
                        key = { _, group -> group.id },
                    ) { index, group ->
                        val header = Formatters.dayHeader(group.endTimeMs, nowMs)
                        val prevHeader = if (index > 0) Formatters.dayHeader(groups[index - 1].endTimeMs, nowMs) else null
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (header != prevHeader) {
                                Text(
                                    text = header,
                                    style = MaterialTheme.typography.labelLarge,
                                    color = palette.inkMuted,
                                    modifier = Modifier.padding(
                                        top = if (index == 0) 2.dp else 12.dp,
                                        start = 4.dp,
                                        bottom = 2.dp,
                                    ),
                                )
                            }
                            SightingGroupRow(
                                group = group,
                                selected = group.representative.id == uiState.selectedSightingId,
                                nowMs = nowMs,
                                onClick = { onSelectSighting(group.representative) },
                            )
                        }
                    }
                    item(key = "bottom_spacer") {
                        Spacer(modifier = Modifier.height(12.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun SightingGroupRow(
    group: SightingGroup,
    selected: Boolean,
    nowMs: Long,
    onClick: () -> Unit,
) {
    val palette = TagTrailThemeTokens.palette
    val sighting = group.representative
    val isSemantic = sighting.kind == SightingKind.SEMANTIC
    val count = group.members.size

    val title = when {
        !sighting.semanticLabel.isNullOrBlank() -> sighting.semanticLabel.orEmpty()
        sighting.latitude != null && sighting.longitude != null ->
            Formatters.coordinates(sighting.latitude!!, sighting.longitude!!)
        else -> "Location unavailable"
    }

    val subtitle = buildString {
        append(Formatters.absoluteTime(sighting.effectiveTimeMs))
        if (isSemantic) {
            append(" · Semantic label")
        } else {
            Formatters.accuracy(sighting.accuracy)?.let { formatted ->
                append(" · ")
                append(formatted)
            }
        }
        if (sighting.providerTimestampMs == null) {
            append(" · recorded")
        }
    }

    val badgeContainer = when {
        selected -> palette.accentSoft
        isSemantic -> palette.warningBadgeFill
        else -> palette.surfaceSubtle
    }
    val badgeBorder = when {
        selected -> palette.accent.copy(alpha = 0.35f)
        isSemantic -> palette.warningBadgeBorder
        else -> palette.border
    }
    val iconTint = when {
        selected -> palette.accent
        isSemantic -> palette.warningBadgeInk
        else -> palette.accent
    }

    Surface(
        onClick = onClick,
        modifier = Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.medium,
        color = if (selected) palette.accentSoft.copy(alpha = 0.55f) else palette.surface,
        border = BorderStroke(
            width = 1.dp,
            color = if (selected) palette.accent.copy(alpha = 0.45f) else palette.border,
        ),
        tonalElevation = 0.dp,
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 64.dp)
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Surface(
                shape = CircleShape,
                color = badgeContainer,
                border = BorderStroke(1.dp, badgeBorder),
                tonalElevation = 0.dp,
            ) {
                Box(
                    modifier = Modifier.size(36.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Place,
                        contentDescription = null,
                        tint = iconTint,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.titleSmall.copy(
                            fontFeatureSettings = if (isSemantic) null else "tnum",
                        ),
                        color = palette.ink,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    if (count > 1) {
                        Surface(
                            shape = CircleShape,
                            color = palette.surfaceSubtle,
                            border = BorderStroke(1.dp, palette.border),
                        ) {
                            Text(
                                text = "×$count",
                                style = MaterialTheme.typography.labelSmall.copy(
                                    fontWeight = FontWeight.SemiBold,
                                    fontFeatureSettings = "tnum",
                                ),
                                color = palette.inkSecondary,
                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                            )
                        }
                    }
                }
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                    color = palette.inkMuted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            Spacer(modifier = Modifier.width(4.dp))

            Text(
                text = Formatters.relativeTime(sighting.effectiveTimeMs, nowMs),
                style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                color = palette.inkMuted,
                maxLines = 1,
            )
        }
    }
}
