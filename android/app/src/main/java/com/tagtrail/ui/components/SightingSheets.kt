package com.tagtrail.ui.components

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material.icons.outlined.OpenInNew
import androidx.compose.material.icons.outlined.Place
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tagtrail.core.Formatters
import com.tagtrail.core.HistoryWindow
import com.tagtrail.core.SemanticPlace
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingGroup
import com.tagtrail.core.SightingKind
import com.tagtrail.core.TrackerDevice
import com.tagtrail.ui.theme.TagTrailThemeTokens
import java.util.Locale

fun openCoordinatesInMaps(
    context: Context,
    latitude: Double,
    longitude: Double,
    label: String,
): Boolean {
    val encodedLabel = Uri.encode(label)
        .replace("(", "%28")
        .replace(")", "%29")
    val geoUri = Uri.parse("geo:$latitude,$longitude?q=$latitude,$longitude($encodedLabel)")
    val geoIntent = Intent(Intent.ACTION_VIEW, geoUri)
    val launchedGeo = runCatching {
        context.startActivity(geoIntent)
    }.isSuccess
    if (launchedGeo) return true

    val webUri = Uri.parse("https://maps.google.com/?q=$latitude,$longitude")
    return runCatching {
        context.startActivity(Intent(Intent.ACTION_VIEW, webUri))
    }.isSuccess
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SightingDetailSheet(
    sighting: Sighting,
    device: TrackerDevice?,
    latestObservationId: String?,
    semanticPlaces: List<SemanticPlace>,
    nowMs: Long,
    onDismiss: () -> Unit,
    onFocusOnMap: (() -> Unit)? = null,
    onMapSemanticPlace: ((label: String, existing: SemanticPlace?) -> Unit)? = null,
    onOpenMapsError: (String) -> Unit = {},
) {
    val palette = TagTrailThemeTokens.palette
    val context = LocalContext.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    val matchingPlace = remember(sighting, semanticPlaces) {
        val label = sighting.semanticLabel ?: return@remember null
        semanticPlaces.firstOrNull {
            it.label.equals(label, ignoreCase = true) &&
                (it.deviceId == null || it.deviceId == sighting.deviceId)
        }
    }

    val effectiveLat = sighting.latitude ?: matchingPlace?.latitude
    val effectiveLon = sighting.longitude ?: matchingPlace?.longitude

    val headline = when {
        !sighting.semanticLabel.isNullOrBlank() -> sighting.semanticLabel.orEmpty()
        sighting.latitude != null && sighting.longitude != null ->
            Formatters.coordinates(sighting.latitude!!, sighting.longitude!!)
        else -> "Location unavailable"
    }

    val statusLabel: String
    val statusColor: Color
    val statusFill: Color
    val statusBorder: Color
    when {
        sighting.id == latestObservationId -> {
            statusLabel = "Latest"
            statusColor = palette.accent
            statusFill = palette.accentSoft
            statusBorder = palette.accent.copy(alpha = 0.28f)
        }
        sighting.kind == SightingKind.SEMANTIC -> {
            statusLabel = "Semantic"
            statusColor = palette.warningBadgeInk
            statusFill = palette.warningBadgeFill
            statusBorder = palette.warningBadgeBorder
        }
        else -> {
            statusLabel = "Historical"
            statusColor = palette.inkSecondary
            statusFill = palette.surfaceSubtle
            statusBorder = palette.border
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surface,
        contentColor = palette.ink,
        tonalElevation = 0.dp,
        dragHandle = { BottomSheetDefaults.DragHandle(color = palette.borderStrong) },
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = headline,
                        style = MaterialTheme.typography.titleLarge.copy(
                            fontFeatureSettings = if (sighting.semanticLabel.isNullOrBlank()) "tnum" else null,
                        ),
                        color = palette.ink,
                        modifier = Modifier.weight(1f, fill = false),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Surface(
                        shape = CircleShape,
                        color = statusFill,
                        border = BorderStroke(1.dp, statusBorder),
                        tonalElevation = 0.dp,
                    ) {
                        Text(
                            text = statusLabel,
                            style = MaterialTheme.typography.labelSmall,
                            color = statusColor,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                        )
                    }
                }
                if (device != null) {
                    Text(
                        text = "${device.name} · ${device.network}",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.inkSecondary,
                    )
                }
            }

            HorizontalDivider(thickness = 1.dp, color = palette.border)

            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (sighting.latitude != null && sighting.longitude != null) {
                    val formatted = Formatters.coordinates(sighting.latitude!!, sighting.longitude!!)
                    val decimal = String.format(Locale.US, "%.6f, %.6f", sighting.latitude, sighting.longitude)
                    DetailFieldRow(label = "Coordinates") {
                        CoordinateText(
                            text = formatted,
                            copyValue = decimal,
                            showCopyAction = true,
                        )
                    }
                } else if (matchingPlace != null) {
                    val formatted = Formatters.coordinates(matchingPlace.latitude, matchingPlace.longitude)
                    val decimal = String.format(Locale.US, "%.6f, %.6f", matchingPlace.latitude, matchingPlace.longitude)
                    DetailFieldRow(label = "Mapped place") {
                        CoordinateText(
                            text = formatted,
                            copyValue = decimal,
                            color = palette.statusWarning,
                            showCopyAction = true,
                        )
                    }
                }

                val timePrefix = if (sighting.providerTimestampMs == null) "Recorded" else "Reported"
                DetailFieldRow(label = timePrefix) {
                    Column {
                        Text(
                            text = Formatters.absoluteTime(sighting.effectiveTimeMs),
                            style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
                            color = palette.ink,
                        )
                        Text(
                            text = Formatters.relativeTime(sighting.effectiveTimeMs, nowMs),
                            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                            color = palette.inkMuted,
                        )
                    }
                }

                sighting.accuracy?.let { meters ->
                    Formatters.accuracy(meters)?.let { formatted ->
                        DetailFieldRow(label = "Accuracy") {
                            Text(
                                text = formatted,
                                style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
                                color = palette.ink,
                            )
                        }
                    }
                }

                sighting.altitude?.let { altitude ->
                    DetailFieldRow(label = "Altitude") {
                        Text(
                            text = "${Math.round(altitude)} m",
                            style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
                            color = palette.ink,
                        )
                    }
                }

                DetailFieldRow(label = "Source") {
                    Text(
                        text = "${sighting.source} · ${sighting.timestampProvenance}",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.inkSecondary,
                    )
                }
            }

            HorizontalDivider(thickness = 1.dp, color = palette.border)

            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (effectiveLat != null && effectiveLon != null) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        if (onFocusOnMap != null) {
                            Button(
                                onClick = {
                                    onDismiss()
                                    onFocusOnMap()
                                },
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = palette.accent,
                                    contentColor = palette.onAccent,
                                ),
                                modifier = Modifier
                                    .weight(1f)
                                    .heightIn(min = 48.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.MyLocation,
                                    contentDescription = null,
                                    modifier = Modifier.size(18.dp),
                                )
                                Spacer(modifier = Modifier.width(6.dp))
                                Text("Show on Map", maxLines = 1)
                            }
                        }

                        OutlinedButton(
                            onClick = {
                                val ok = openCoordinatesInMaps(
                                    context = context,
                                    latitude = effectiveLat,
                                    longitude = effectiveLon,
                                    label = device?.name ?: headline,
                                )
                                if (!ok) {
                                    onOpenMapsError("No maps app is available on this device.")
                                }
                            },
                            shape = RoundedCornerShape(10.dp),
                            colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                            modifier = Modifier
                                .weight(1f)
                                .heightIn(min = 48.dp),
                            border = BorderStroke(1.dp, palette.border),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.OpenInNew,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Open in Maps", maxLines = 1)
                        }
                    }
                }

                if (sighting.kind == SightingKind.SEMANTIC &&
                    !sighting.semanticLabel.isNullOrBlank() &&
                    onMapSemanticPlace != null
                ) {
                    val label = sighting.semanticLabel.orEmpty()
                    OutlinedButton(
                        onClick = {
                            onDismiss()
                            onMapSemanticPlace(label, matchingPlace)
                        },
                        shape = RoundedCornerShape(10.dp),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = palette.ink),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp),
                        border = BorderStroke(1.dp, palette.border),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Place,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                        Text(if (matchingPlace == null) "Map Approximate Place" else "Edit Mapped Place")
                    }
                }
            }
        }
    }
}

@Composable
private fun DetailFieldRow(
    label: String,
    content: @Composable () -> Unit,
) {
    val palette = TagTrailThemeTokens.palette
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = palette.inkMuted,
            modifier = Modifier.width(96.dp),
        )
        Column(modifier = Modifier.weight(1f)) {
            content()
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SemanticPlaceDialog(
    initialLabel: String = "",
    initialLatitude: Double? = null,
    initialLongitude: Double? = null,
    initialDeviceId: String? = null,
    availableDeviceId: String? = null,
    availableDeviceName: String? = null,
    isEditing: Boolean = initialLatitude != null && initialLongitude != null,
    scopeHint: String? = null,
    onDismiss: () -> Unit,
    onSave: (deviceId: String?, label: String, latitude: Double, longitude: Double) -> Unit,
) {
    val palette = TagTrailThemeTokens.palette
    var label by remember(initialLabel) { mutableStateOf(initialLabel) }
    var latText by remember(initialLatitude) {
        mutableStateOf(initialLatitude?.let { String.format(Locale.US, "%.6f", it) }.orEmpty())
    }
    var lonText by remember(initialLongitude) {
        mutableStateOf(initialLongitude?.let { String.format(Locale.US, "%.6f", it) }.orEmpty())
    }
    var scopedToDevice by remember(initialDeviceId, availableDeviceId) {
        mutableStateOf(initialDeviceId != null && availableDeviceId != null)
    }
    var validationError by remember { mutableStateOf<String?>(null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.surface,
        titleContentColor = palette.ink,
        textContentColor = palette.inkSecondary,
        tonalElevation = 0.dp,
        title = {
            Text(
                when {
                    isEditing -> "Edit semantic place"
                    initialLabel.isBlank() -> "Add semantic place"
                    else -> "Map approximate place"
                },
            )
        },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(
                    text = scopeHint ?: "Assign approximate coordinates to a label like Home or Office without altering raw reports.",
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.inkSecondary,
                )

                OutlinedTextField(
                    value = label,
                    onValueChange = {
                        label = it
                        validationError = null
                    },
                    label = { Text("Place label") },
                    placeholder = { Text("Home") },
                    singleLine = true,
                    shape = RoundedCornerShape(10.dp),
                    colors = calmTextFieldColors(),
                    modifier = Modifier.fillMaxWidth(),
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    OutlinedTextField(
                        value = latText,
                        onValueChange = {
                            latText = it
                            validationError = null
                        },
                        label = { Text("Latitude") },
                        placeholder = { Text("37.7749") },
                        singleLine = true,
                        shape = RoundedCornerShape(10.dp),
                        colors = calmTextFieldColors(),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Text),
                        textStyle = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedTextField(
                        value = lonText,
                        onValueChange = {
                            lonText = it
                            validationError = null
                        },
                        label = { Text("Longitude") },
                        placeholder = { Text("-122.4194") },
                        singleLine = true,
                        shape = RoundedCornerShape(10.dp),
                        colors = calmTextFieldColors(),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Text),
                        textStyle = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
                        modifier = Modifier.weight(1f),
                    )
                }

                if (availableDeviceId != null) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = "Applies to",
                            style = MaterialTheme.typography.labelMedium,
                            color = palette.inkSecondary,
                        )
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            CalmFilterChip(
                                selected = !scopedToDevice,
                                onClick = { scopedToDevice = false },
                                label = "All trackers",
                            )
                            CalmFilterChip(
                                selected = scopedToDevice,
                                onClick = { scopedToDevice = true },
                                label = availableDeviceName ?: "This tracker",
                            )
                        }
                    }
                }

                if (validationError != null) {
                    Text(
                        text = validationError.orEmpty(),
                        style = MaterialTheme.typography.labelSmall,
                        color = palette.statusError,
                    )
                }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    val trimmedLabel = label.trim()
                    val lat = latText.trim().toDoubleOrNull()
                    val lon = lonText.trim().toDoubleOrNull()
                    when {
                        trimmedLabel.isEmpty() -> validationError = "Enter a label for this place."
                        lat == null || !lat.isFinite() || lat !in -90.0..90.0 ->
                            validationError = "Latitude must be between -90 and 90."
                        lon == null || !lon.isFinite() || lon !in -180.0..180.0 ->
                            validationError = "Longitude must be between -180 and 180."
                        else -> onSave(
                            if (scopedToDevice) availableDeviceId else null,
                            trimmedLabel,
                            lat,
                            lon,
                        )
                    }
                },
                shape = RoundedCornerShape(10.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = palette.accent,
                    contentColor = palette.onAccent,
                ),
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text("Save")
            }
        },
        dismissButton = {
            TextButton(
                onClick = onDismiss,
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text("Cancel")
            }
        },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DevicePickerSheet(
    devices: List<TrackerDevice>,
    selectedDeviceId: String?,
    latestSightings: Map<String, Sighting>,
    nowMs: Long,
    onSelect: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = TagTrailThemeTokens.palette
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surface,
        contentColor = palette.ink,
        tonalElevation = 0.dp,
        dragHandle = { BottomSheetDefaults.DragHandle(color = palette.borderStrong) },
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 24.dp),
        ) {
            Text(
                text = "Switch tracker",
                style = MaterialTheme.typography.titleMedium,
                color = palette.ink,
                modifier = Modifier.padding(horizontal = 20.dp, vertical = 10.dp),
            )
            HorizontalDivider(thickness = 1.dp, color = palette.border)
            if (devices.isEmpty()) {
                Text(
                    text = "No trackers discovered yet.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = palette.inkSecondary,
                    modifier = Modifier.padding(20.dp),
                )
            } else {
                LazyColumn(
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    items(devices, key = { it.id }) { device ->
                        val selected = device.id == selectedDeviceId
                        val latest = latestSightings[device.id]
                        Surface(
                            onClick = {
                                onSelect(device.id)
                                onDismiss()
                            },
                            color = if (selected) palette.accentSoft.copy(alpha = 0.5f) else palette.surface,
                            tonalElevation = 0.dp,
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 64.dp)
                                    .padding(horizontal = 20.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                TrackerGlyph(
                                    deviceName = device.name,
                                    active = selected || device.trackingEnabled,
                                )
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = device.name,
                                        style = MaterialTheme.typography.bodyLarge,
                                        color = palette.ink,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    val subtitle = buildString {
                                        append(device.network)
                                        if (latest != null) {
                                            append(" · ")
                                            append(Formatters.relativeTime(latest.effectiveTimeMs, nowMs))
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
                                if (selected) {
                                    Icon(
                                        imageVector = Icons.Rounded.Check,
                                        contentDescription = "Selected",
                                        tint = palette.accent,
                                    )
                                }
                            }
                        }
                        HorizontalDivider(
                            thickness = 1.dp,
                            color = palette.border,
                            modifier = Modifier.padding(horizontal = 20.dp),
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MapHistorySheet(
    deviceName: String?,
    historyWindow: HistoryWindow,
    groups: List<SightingGroup>,
    latestObservation: Sighting?,
    selectedSightingId: String?,
    nowMs: Long,
    onSetHistoryWindow: (HistoryWindow) -> Unit,
    onSelectSightingOnMap: (Sighting) -> Unit,
    onOpenSightingDetails: (Sighting) -> Unit,
    onOpenFullHistory: () -> Unit,
    onDismiss: () -> Unit,
) {
    val palette = TagTrailThemeTokens.palette
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val recentGroups = remember(groups) { groups.take(15) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surface,
        contentColor = palette.ink,
        tonalElevation = 0.dp,
        dragHandle = { BottomSheetDefaults.DragHandle(color = palette.borderStrong) },
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 24.dp),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 20.dp, end = 8.dp, top = 4.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Recent History",
                        style = MaterialTheme.typography.titleMedium,
                        color = palette.ink,
                    )
                    Text(
                        text = buildString {
                            append(deviceName ?: "No tracker")
                            if (groups.isNotEmpty()) {
                                append(" · ")
                                append(groups.size)
                                append(" in ")
                                append(historyWindow.label)
                            }
                        },
                        style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                        color = palette.inkMuted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                TextButton(
                    onClick = {
                        onDismiss()
                        onOpenFullHistory()
                    },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text("Full History")
                    Spacer(modifier = Modifier.width(4.dp))
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.ArrowForward,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                    )
                }
            }

            LazyRow(
                contentPadding = PaddingValues(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.padding(bottom = 8.dp),
            ) {
                items(HistoryWindow.entries, key = { it.name }) { window ->
                    CalmFilterChip(
                        selected = window == historyWindow,
                        onClick = { onSetHistoryWindow(window) },
                        label = window.label,
                        tabularNums = true,
                    )
                }
            }

            HorizontalDivider(thickness = 1.dp, color = palette.border)

            if (recentGroups.isEmpty()) {
                val canShow24h = historyWindow == HistoryWindow.ONE_HOUR
                Box(modifier = Modifier.padding(horizontal = 20.dp, vertical = 18.dp)) {
                    EmptyStateCard(
                        icon = Icons.Outlined.Schedule,
                        iconTint = if (latestObservation != null) palette.statusWarning else palette.inkMuted,
                        title = if (latestObservation != null) {
                            "No sightings in ${historyWindow.label}"
                        } else {
                            "No sightings recorded yet"
                        },
                        body = if (latestObservation != null) {
                            "Latest report was ${Formatters.relativeTime(latestObservation.effectiveTimeMs, nowMs)}."
                        } else {
                            "Use Locate Now on the map to fetch this tracker's latest position."
                        },
                        primaryActionLabel = if (latestObservation != null) {
                            if (canShow24h) "Show 24h" else "Show All"
                        } else {
                            null
                        },
                        onPrimaryAction = if (latestObservation != null) {
                            { onSetHistoryWindow(if (canShow24h) HistoryWindow.TWENTY_FOUR_HOURS else HistoryWindow.ALL) }
                        } else {
                            null
                        },
                    )
                }
            } else {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 380.dp),
                ) {
                    items(recentGroups, key = { it.id }) { group ->
                        val sighting = group.representative
                        val selected = sighting.id == selectedSightingId
                        val isSemantic = sighting.kind == SightingKind.SEMANTIC
                        val title = when {
                            !sighting.semanticLabel.isNullOrBlank() -> sighting.semanticLabel.orEmpty()
                            sighting.latitude != null && sighting.longitude != null ->
                                Formatters.coordinates(sighting.latitude!!, sighting.longitude!!)
                            else -> "Location unavailable"
                        }
                        val subtitle = buildString {
                            append(Formatters.relativeTime(sighting.effectiveTimeMs, nowMs))
                            append(" · ")
                            append(Formatters.absoluteTime(sighting.effectiveTimeMs))
                        }

                        Surface(
                            onClick = {
                                onSelectSightingOnMap(sighting)
                                onDismiss()
                            },
                            color = if (selected) palette.accentSoft.copy(alpha = 0.5f) else palette.surface,
                            tonalElevation = 0.dp,
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 60.dp)
                                    .padding(start = 20.dp, end = 8.dp, top = 8.dp, bottom = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                Surface(
                                    shape = CircleShape,
                                    color = when {
                                        selected -> palette.accentSoft
                                        isSemantic -> palette.warningBadgeFill
                                        else -> palette.surfaceSubtle
                                    },
                                    border = BorderStroke(
                                        1.dp,
                                        when {
                                            selected -> palette.accent.copy(alpha = 0.35f)
                                            isSemantic -> palette.warningBadgeBorder
                                            else -> palette.border
                                        },
                                    ),
                                    tonalElevation = 0.dp,
                                ) {
                                    Box(
                                        modifier = Modifier.size(34.dp),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Icon(
                                            imageVector = Icons.Outlined.Place,
                                            contentDescription = null,
                                            tint = when {
                                                selected -> palette.accent
                                                isSemantic -> palette.warningBadgeInk
                                                else -> palette.accent
                                            },
                                            modifier = Modifier.size(16.dp),
                                        )
                                    }
                                }
                                Column(
                                    modifier = Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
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
                                        if (group.members.size > 1) {
                                            Surface(
                                                shape = CircleShape,
                                                color = palette.surfaceSubtle,
                                                border = BorderStroke(1.dp, palette.border),
                                                tonalElevation = 0.dp,
                                            ) {
                                                Text(
                                                    text = "×${group.members.size}",
                                                    style = MaterialTheme.typography.labelSmall.copy(
                                                        fontWeight = FontWeight.SemiBold,
                                                        fontFeatureSettings = "tnum",
                                                    ),
                                                    color = palette.inkSecondary,
                                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp),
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
                                IconButton(
                                    onClick = {
                                        onDismiss()
                                        onOpenSightingDetails(sighting)
                                    },
                                    modifier = Modifier.size(48.dp),
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Info,
                                        contentDescription = "Sighting details",
                                        tint = palette.inkSecondary,
                                        modifier = Modifier.size(18.dp),
                                    )
                                }
                            }
                        }
                        HorizontalDivider(
                            thickness = 1.dp,
                            color = palette.border,
                            modifier = Modifier.padding(horizontal = 20.dp),
                        )
                    }
                }
            }
        }
    }
}
