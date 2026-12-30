package com.tagtrail.ui.map

import android.content.ComponentCallbacks2
import android.content.res.Configuration
import android.graphics.RectF
import android.os.Bundle
import android.view.Gravity
import android.view.View
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.DarkMode
import androidx.compose.material.icons.outlined.FilterCenterFocus
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.LightMode
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material.icons.outlined.OpenInNew
import androidx.compose.material.icons.outlined.VolumeUp
import androidx.compose.material.icons.rounded.Contrast
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.tagtrail.core.ConnectionState
import com.tagtrail.core.Formatters
import com.tagtrail.core.HistoryWindow
import com.tagtrail.core.MapStyleOption
import com.tagtrail.core.SemanticPlace
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingKind
import com.tagtrail.core.TagTrailUiState
import com.tagtrail.ui.components.DevicePickerSheet
import com.tagtrail.ui.components.MapHistorySheet
import com.tagtrail.ui.components.StageProgressBanner
import com.tagtrail.ui.components.StatusDot
import com.tagtrail.ui.components.openCoordinatesInMaps
import com.tagtrail.ui.theme.TagTrailThemeTokens
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.LineLayer
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.android.style.sources.GeoJsonSource
import org.maplibre.geojson.Feature
import org.maplibre.geojson.FeatureCollection
import org.maplibre.geojson.LineString
import org.maplibre.geojson.Point
import java.util.concurrent.atomic.AtomicBoolean

private const val STYLE_LIGHT_URL = "https://basemaps.cartocdn.com/gl/positron-gl-style/style.json"
private const val STYLE_DARK_URL = "https://basemaps.cartocdn.com/gl/dark-matter-gl-style/style.json"

private const val SRC_TRAILS = "tagtrail-trails-source"
private const val SRC_POINTS = "tagtrail-points-source"
private const val SRC_PLACES = "tagtrail-places-source"

private const val LAYER_TRAILS = "tagtrail-trails-layer"
private const val LAYER_PLACES = "tagtrail-places-layer"
private const val LAYER_PLACES_LABELS = "tagtrail-places-labels"
private const val LAYER_HISTORY_POINTS = "tagtrail-history-points"
private const val LAYER_SELECTED_POINT = "tagtrail-selected-point"

private const val PROP_SIGHTING_ID = "sighting_id"
private const val PROP_SELECTED = "selected"
private const val PROP_PLACE_ID = "place_id"
private const val PROP_PLACE_LABEL = "label"

@Composable
fun MapScreen(
    uiState: TagTrailUiState,
    isDarkTheme: Boolean,
    nowMs: Long,
    onSelectDevice: (String) -> Unit,
    onSelectSighting: (String?) -> Unit,
    onOpenSightingDetails: (Sighting) -> Unit,
    onLocateNow: () -> Unit,
    onStartSound: (String) -> Unit,
    onStopSound: (String) -> Unit,
    onCancelOperation: () -> Unit,
    onSetMapStyle: (MapStyleOption) -> Unit,
    onSetHistoryWindow: (HistoryWindow) -> Unit = {},
    onOpenHistoryTab: () -> Unit = {},
    onOpenMapsError: (String) -> Unit,
    modifier: Modifier = Modifier,
    isVisible: Boolean = true,
    focusRequestId: Int = 0,
    applyBottomSystemBarInset: Boolean = false,
) {
    val palette = TagTrailThemeTokens.palette
    val reducedMotion = TagTrailThemeTokens.reducedMotion
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val density = LocalDensity.current
    val layoutDirection = LocalLayoutDirection.current

    var showDevicePicker by remember { mutableStateOf(false) }
    var showHistorySheet by remember { mutableStateOf(false) }
    var mapLoadFailed by remember { mutableStateOf(false) }
    var mapRef by remember { mutableStateOf<MapLibreMap?>(null) }
    var loadedStyleUrl by remember { mutableStateOf<String?>(null) }
    var fitRequestToken by remember { mutableIntStateOf(0) }
    var lastAutoFitKey by remember { mutableStateOf<String?>(null) }
    var lastHandledFocusToken by remember { mutableIntStateOf(0) }
    var compactCardHeightPx by remember { mutableIntStateOf(0) }
    var bottomStackHeightPx by remember { mutableIntStateOf(0) }

    val styleUrl = if (isDarkTheme) STYLE_DARK_URL else STYLE_LIGHT_URL
    val currentOnSelectSighting by rememberUpdatedState(onSelectSighting)
    val currentObservations by rememberUpdatedState(uiState.observations)
    val currentIsVisible by rememberUpdatedState(isVisible)
    val tapRadiusPx = with(density) { 22.dp.toPx() }
    val fitPaddingPx = with(density) { 56.dp.toPx().toInt() }
    val fitTopPaddingPx = with(density) { 104.dp.toPx().toInt() }
    val defaultFitBottomPx = with(density) { 196.dp.toPx().toInt() }
    val safeLeftPx = WindowInsets.safeDrawing.getLeft(density, layoutDirection)
    val safeBottomPx = if (applyBottomSystemBarInset) WindowInsets.safeDrawing.getBottom(density) else 0
    val horizontalMarginPx = with(density) { 14.dp.toPx().toInt() }
    val attributionGapPx = with(density) { 18.dp.toPx().toInt() }
    val dynamicFitBottomPx = maxOf(defaultFitBottomPx, bottomStackHeightPx + with(density) { 24.dp.toPx().toInt() })

    val mapLifecycle = remember {
        object {
            val disposed = AtomicBoolean(false)
            var started = false
            var resumed = false
            var clickListener: MapLibreMap.OnMapClickListener? = null
        }
    }

    val mapView = remember {
        MapView(context).apply {
            onCreate(Bundle())
        }
    }

    DisposableEffect(lifecycleOwner, mapView) {
        val failListener = MapView.OnDidFailLoadingMapListener {
            if (!mapLifecycle.disposed.get()) mapLoadFailed = true
        }
        val finishListener = MapView.OnDidFinishLoadingMapListener {
            if (!mapLifecycle.disposed.get()) mapLoadFailed = false
        }
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> {
                    if (!mapLifecycle.started) {
                        mapLifecycle.started = true
                        mapView.onStart()
                    }
                }
                Lifecycle.Event.ON_RESUME -> {
                    if (currentIsVisible && !mapLifecycle.resumed) {
                        mapLifecycle.resumed = true
                        mapView.onResume()
                    }
                }
                Lifecycle.Event.ON_PAUSE -> {
                    if (mapLifecycle.resumed) {
                        mapLifecycle.resumed = false
                        mapView.onPause()
                    }
                }
                Lifecycle.Event.ON_STOP -> {
                    if (mapLifecycle.started) {
                        mapLifecycle.started = false
                        mapView.onStop()
                    }
                }
                else -> Unit
            }
        }
        val memoryCallbacks = object : ComponentCallbacks2 {
            override fun onConfigurationChanged(newConfig: Configuration) = Unit
            override fun onLowMemory() {
                if (!mapLifecycle.disposed.get()) mapView.onLowMemory()
            }
            override fun onTrimMemory(level: Int) {
                if (!mapLifecycle.disposed.get() && level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
                    mapView.onLowMemory()
                }
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        context.applicationContext.registerComponentCallbacks(memoryCallbacks)
        mapView.addOnDidFailLoadingMapListener(failListener)
        mapView.addOnDidFinishLoadingMapListener(finishListener)
        onDispose {
            mapLifecycle.disposed.set(true)
            lifecycleOwner.lifecycle.removeObserver(observer)
            context.applicationContext.unregisterComponentCallbacks(memoryCallbacks)
            mapView.removeOnDidFailLoadingMapListener(failListener)
            mapView.removeOnDidFinishLoadingMapListener(finishListener)
            runCatching {
                mapLifecycle.clickListener?.let { listener ->
                    mapRef?.removeOnMapClickListener(listener)
                }
                mapLifecycle.clickListener = null
                mapRef = null
                if (mapLifecycle.resumed) {
                    mapLifecycle.resumed = false
                    mapView.onPause()
                }
                if (mapLifecycle.started) {
                    mapLifecycle.started = false
                    mapView.onStop()
                }
                mapView.onDestroy()
            }
        }
    }

    // Pause GPU rendering when hidden behind another tab while preserving loaded CARTO tiles.
    LaunchedEffect(isVisible, mapView) {
        if (mapLifecycle.disposed.get()) return@LaunchedEffect
        val isAtLeastResumed = lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
        if (isVisible && isAtLeastResumed && !mapLifecycle.resumed) {
            mapLifecycle.resumed = true
            mapView.onResume()
        } else if (!isVisible && mapLifecycle.resumed) {
            mapLifecycle.resumed = false
            mapView.onPause()
        }
    }

    val activeSighting = uiState.selectedSighting ?: uiState.latestObservation
    val matchingPlace = remember(activeSighting, uiState.semanticPlaces) {
        val sighting = activeSighting ?: return@remember null
        val label = sighting.semanticLabel ?: return@remember null
        uiState.semanticPlaces.firstOrNull {
            it.label.equals(label, ignoreCase = true) &&
                (it.deviceId == null || it.deviceId == sighting.deviceId)
        }
    }

    val accentColor = palette.accent.toArgb()
    val surfaceColor = palette.surface.toArgb()
    val warningColor = palette.statusWarning.toArgb()
    val inkColor = palette.ink.toArgb()
    val inkSecondaryColor = palette.inkSecondary.toArgb()
    val historyStrokeColor = if (isDarkTheme) palette.canvas.toArgb() else palette.surface.toArgb()

    // Keep MapLibre attribution cleanly positioned above the compact sighting card & opposite the Locate FAB
    LaunchedEffect(mapRef, safeLeftPx, safeBottomPx, compactCardHeightPx, inkSecondaryColor) {
        val map = mapRef ?: return@LaunchedEffect
        val attributionBottom = if (compactCardHeightPx > 0) {
            safeBottomPx + compactCardHeightPx + with(density) { 14.dp.toPx().toInt() } + attributionGapPx
        } else {
            safeBottomPx + with(density) { 132.dp.toPx().toInt() }
        }
        map.uiSettings.setAttributionGravity(Gravity.BOTTOM or Gravity.START)
        map.uiSettings.setAttributionMargins(
            safeLeftPx + horizontalMarginPx,
            0,
            0,
            attributionBottom,
        )
        map.uiSettings.setAttributionTintColor(inkSecondaryColor)
    }

    // Load or swap MapLibre style cleanly
    LaunchedEffect(mapRef, styleUrl) {
        val map = mapRef ?: return@LaunchedEffect
        if (loadedStyleUrl == styleUrl && map.style?.isFullyLoaded == true) return@LaunchedEffect
        mapLoadFailed = false
        map.setStyle(Style.Builder().fromUri(styleUrl)) { style ->
            if (mapLifecycle.disposed.get()) return@setStyle
            ensureTagTrailLayers(
                style = style,
                accentColor = accentColor,
                surfaceColor = surfaceColor,
                warningColor = warningColor,
                inkColor = inkColor,
                historyStrokeColor = historyStrokeColor,
            )
            loadedStyleUrl = styleUrl
            updateTagTrailGeoJson(
                style = style,
                trailSegments = uiState.trailSegments,
                observations = uiState.observations,
                selectedSightingId = activeSighting?.id,
                semanticPlaces = uiState.semanticPlaces,
                selectedDeviceId = uiState.selectedDeviceId,
            )
        }
    }

    // Update GeoJSON sources smoothly whenever data or selection changes
    LaunchedEffect(
        mapRef,
        loadedStyleUrl,
        uiState.trailSegments,
        uiState.observations,
        activeSighting?.id,
        uiState.semanticPlaces,
        uiState.selectedDeviceId,
        accentColor,
        surfaceColor,
        warningColor,
        inkColor,
        historyStrokeColor,
    ) {
        val style = mapRef?.style ?: return@LaunchedEffect
        if (!style.isFullyLoaded) return@LaunchedEffect
        ensureTagTrailLayers(
            style = style,
            accentColor = accentColor,
            surfaceColor = surfaceColor,
            warningColor = warningColor,
            inkColor = inkColor,
            historyStrokeColor = historyStrokeColor,
        )
        updateTagTrailGeoJson(
            style = style,
            trailSegments = uiState.trailSegments,
            observations = uiState.observations,
            selectedSightingId = activeSighting?.id,
            semanticPlaces = uiState.semanticPlaces,
            selectedDeviceId = uiState.selectedDeviceId,
        )
    }

    // Focus camera cleanly when the user taps "Show on Map" from History / Details
    val autoFitKey = "${uiState.selectedDeviceId}|${uiState.historyWindow}|${uiState.observations.isNotEmpty()}"
    LaunchedEffect(mapRef, loadedStyleUrl, focusRequestId, uiState.selectedSighting?.id) {
        val map = mapRef ?: return@LaunchedEffect
        if (loadedStyleUrl == null) return@LaunchedEffect
        if (focusRequestId <= 0 || focusRequestId == lastHandledFocusToken) return@LaunchedEffect

        val target = uiState.selectedSighting
        val targetPlace = target?.semanticLabel?.let { label ->
            uiState.semanticPlaces.firstOrNull {
                it.label.equals(label, ignoreCase = true) &&
                    (it.deviceId == null || it.deviceId == target.deviceId)
            }
        }
        val lat = target?.latitude ?: targetPlace?.latitude
        val lon = target?.longitude ?: targetPlace?.longitude
        if (lat == null || lon == null) return@LaunchedEffect

        lastHandledFocusToken = focusRequestId
        lastAutoFitKey = autoFitKey
        val zoom = maxOf(map.cameraPosition.zoom, 15.5).coerceAtMost(17.5)
        val update = CameraUpdateFactory.newLatLngZoom(LatLng(lat, lon), zoom)
        if (reducedMotion) map.moveCamera(update) else map.animateCamera(update, 360)
    }

    // Auto-fit strictly on initial load, device change, window change, or explicit Fit Trail tap
    LaunchedEffect(mapRef, loadedStyleUrl, autoFitKey, fitRequestToken, dynamicFitBottomPx) {
        val map = mapRef ?: return@LaunchedEffect
        if (loadedStyleUrl == null) return@LaunchedEffect
        if (focusRequestId > 0 && focusRequestId != lastHandledFocusToken) return@LaunchedEffect
        val explicitTap = fitRequestToken > 0 && lastAutoFitKey == autoFitKey
        if (!explicitTap && lastAutoFitKey == autoFitKey) return@LaunchedEffect

        val coordinates = collectMapLatLngs(
            observations = uiState.observations,
            latestObservation = uiState.latestObservation,
            semanticPlaces = uiState.semanticPlaces,
            selectedDeviceId = uiState.selectedDeviceId,
        )
        if (coordinates.isEmpty()) return@LaunchedEffect

        lastAutoFitKey = autoFitKey
        val minLat = coordinates.minOf { it.latitude }
        val maxLat = coordinates.maxOf { it.latitude }
        val minLon = coordinates.minOf { it.longitude }
        val maxLon = coordinates.maxOf { it.longitude }
        val isSingleCluster = coordinates.size == 1 ||
            (maxLat - minLat < 0.0002 && maxLon - minLon < 0.0002)

        if (isSingleCluster) {
            val center = LatLng((minLat + maxLat) / 2.0, (minLon + maxLon) / 2.0)
            val update = CameraUpdateFactory.newLatLngZoom(center, 15.5)
            if (reducedMotion) map.moveCamera(update) else map.animateCamera(update, 350)
        } else {
            runCatching {
                val bounds = LatLngBounds.Builder().includes(coordinates).build()
                val update = CameraUpdateFactory.newLatLngBounds(
                    bounds,
                    fitPaddingPx,
                    fitTopPaddingPx,
                    fitPaddingPx,
                    dynamicFitBottomPx,
                )
                if (reducedMotion) map.moveCamera(update) else map.animateCamera(update, 420)
            }
        }
    }

    Box(modifier = modifier.fillMaxSize()) {
        AndroidView(
            modifier = Modifier.fillMaxSize(),
            factory = {
                mapView.apply {
                    visibility = if (isVisible) View.VISIBLE else View.INVISIBLE
                    getMapAsync { map ->
                        if (mapLifecycle.disposed.get()) return@getMapAsync
                        map.uiSettings.isRotateGesturesEnabled = false
                        map.uiSettings.isTiltGesturesEnabled = false
                        map.uiSettings.isCompassEnabled = false
                        map.uiSettings.isAttributionEnabled = true
                        map.uiSettings.isLogoEnabled = false
                        val listener = MapLibreMap.OnMapClickListener { latLng ->
                            val screenPoint = map.projection.toScreenLocation(latLng)
                            val rect = RectF(
                                screenPoint.x - tapRadiusPx,
                                screenPoint.y - tapRadiusPx,
                                screenPoint.x + tapRadiusPx,
                                screenPoint.y + tapRadiusPx,
                            )
                            val hit = map.queryRenderedFeatures(
                                rect,
                                LAYER_SELECTED_POINT,
                                LAYER_HISTORY_POINTS,
                                LAYER_PLACES,
                                LAYER_PLACES_LABELS,
                            )
                            val topFeature = hit.firstOrNull() ?: return@OnMapClickListener false
                            val hitSightingId = topFeature.getStringProperty(PROP_SIGHTING_ID)
                            if (!hitSightingId.isNullOrBlank()) {
                                currentOnSelectSighting(hitSightingId)
                                return@OnMapClickListener true
                            }
                            val hitPlaceLabel = topFeature.getStringProperty(PROP_PLACE_LABEL)
                            if (!hitPlaceLabel.isNullOrBlank()) {
                                val matchingSighting = currentObservations.firstOrNull {
                                    it.kind == SightingKind.SEMANTIC &&
                                        it.semanticLabel.equals(hitPlaceLabel, ignoreCase = true)
                                }
                                if (matchingSighting != null) {
                                    currentOnSelectSighting(matchingSighting.id)
                                    return@OnMapClickListener true
                                }
                            }
                            false
                        }
                        mapLifecycle.clickListener = listener
                        map.addOnMapClickListener(listener)
                        mapRef = map
                    }
                }
            },
            update = { view ->
                view.visibility = if (isVisible) View.VISIBLE else View.INVISIBLE
            },
        )

        // Floating top controls respecting status bar and cutout insets
        if (isVisible) BoxWithConstraints(
            modifier = Modifier
                .fillMaxWidth()
                .align(Alignment.TopCenter)
                .windowInsetsPadding(
                    WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal),
                )
                .padding(horizontal = 14.dp, vertical = 12.dp),
        ) {
            val showStyleLabel = maxWidth >= 400.dp
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(
                        modifier = Modifier.weight(1f),
                        contentAlignment = Alignment.CenterStart,
                    ) {
                        Surface(
                            onClick = { showDevicePicker = true },
                            shape = CircleShape,
                            color = palette.surface.copy(alpha = 0.96f),
                            border = BorderStroke(1.dp, palette.border),
                            tonalElevation = 0.dp,
                            shadowElevation = 1.dp,
                            modifier = Modifier.heightIn(min = 48.dp),
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                StatusDot(state = uiState.connectionState, size = 8.dp)
                                Text(
                                    text = uiState.selectedDevice?.name
                                        ?: if (uiState.devices.isEmpty()) "No trackers" else "Select tracker",
                                    style = MaterialTheme.typography.titleSmall,
                                    color = palette.ink,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false),
                                )
                                if (uiState.isDemoMode) {
                                    Surface(
                                        shape = CircleShape,
                                        color = palette.accentSoft,
                                        tonalElevation = 0.dp,
                                    ) {
                                        Text(
                                            text = "Demo",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = palette.accent,
                                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                        )
                                    }
                                }
                                Icon(
                                    imageVector = Icons.Rounded.KeyboardArrowDown,
                                    contentDescription = "Switch tracker",
                                    tint = palette.inkSecondary,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        }
                    }

                    // Single compact map-style toggle control
                    val nextStyle = when (uiState.mapStyle) {
                        MapStyleOption.AUTO -> MapStyleOption.LIGHT
                        MapStyleOption.LIGHT -> MapStyleOption.DARK
                        MapStyleOption.DARK -> MapStyleOption.AUTO
                    }
                    val styleIcon = when (uiState.mapStyle) {
                        MapStyleOption.AUTO -> Icons.Rounded.Contrast
                        MapStyleOption.LIGHT -> Icons.Outlined.LightMode
                        MapStyleOption.DARK -> Icons.Outlined.DarkMode
                    }
                    Surface(
                        onClick = { onSetMapStyle(nextStyle) },
                        shape = CircleShape,
                        color = palette.surface.copy(alpha = 0.96f),
                        border = BorderStroke(1.dp, palette.border),
                        tonalElevation = 0.dp,
                        shadowElevation = 1.dp,
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) {
                        if (showStyleLabel) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                Icon(
                                    imageVector = styleIcon,
                                    contentDescription = "Map style: ${uiState.mapStyle.label}. Tap to switch.",
                                    tint = palette.ink,
                                    modifier = Modifier.size(18.dp),
                                )
                                Text(
                                    text = uiState.mapStyle.label,
                                    style = MaterialTheme.typography.labelMedium,
                                    color = palette.ink,
                                    maxLines = 1,
                                )
                            }
                        } else {
                            Box(
                                modifier = Modifier.size(48.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    imageVector = styleIcon,
                                    contentDescription = "Map style: ${uiState.mapStyle.label}. Tap to switch.",
                                    tint = palette.ink,
                                    modifier = Modifier.size(18.dp),
                                )
                            }
                        }
                    }

                    // Fit Trail button
                    Surface(
                        shape = CircleShape,
                        color = palette.surface.copy(alpha = 0.96f),
                        border = BorderStroke(1.dp, palette.border),
                        tonalElevation = 0.dp,
                        shadowElevation = 1.dp,
                    ) {
                        IconButton(
                            onClick = { fitRequestToken += 1 },
                            enabled = uiState.observations.isNotEmpty() || uiState.latestObservation != null,
                            modifier = Modifier.size(48.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.FilterCenterFocus,
                                contentDescription = "Fit trail",
                                tint = if (uiState.observations.isNotEmpty() || uiState.latestObservation != null) {
                                    palette.ink
                                } else {
                                    palette.inkMuted
                                },
                                modifier = Modifier.size(20.dp),
                            )
                        }
                    }
                }

                StageProgressBanner(
                    visible = uiState.isBusy,
                    message = uiState.pollStageMessage ?: "Locating tracker…",
                    onCancel = onCancelOperation,
                )

                AnimatedVisibility(
                    visible = mapLoadFailed,
                    enter = fadeIn(tween(if (reducedMotion) 0 else 160)),
                    exit = fadeOut(tween(if (reducedMotion) 0 else 120)),
                ) {
                    Surface(
                        shape = MaterialTheme.shapes.medium,
                        color = palette.surface.copy(alpha = 0.96f),
                        border = BorderStroke(1.dp, palette.warningBadgeBorder),
                        tonalElevation = 0.dp,
                        shadowElevation = 1.dp,
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.CloudOff,
                                contentDescription = null,
                                tint = palette.warningBadgeInk,
                                modifier = Modifier.size(18.dp),
                            )
                            Text(
                                text = "Map tiles unavailable offline. Sightings and coordinates still work.",
                                style = MaterialTheme.typography.bodySmall,
                                color = palette.inkSecondary,
                            )
                        }
                    }
                }

                if (uiState.trimmedMapPointCount > 0) {
                    Surface(
                        shape = CircleShape,
                        color = palette.surface.copy(alpha = 0.94f),
                        border = BorderStroke(1.dp, palette.border),
                        tonalElevation = 0.dp,
                    ) {
                        Text(
                            text = "${uiState.trimmedMapPointCount} older points omitted for smoothness",
                            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                            color = palette.inkMuted,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                        )
                    }
                }
            }
        }

        // Single calm floating hero card with Locate Now, Play/Stop Sound, and History sheet trigger
        if (isVisible) Box(
            modifier = Modifier
                .fillMaxWidth()
                .align(Alignment.BottomCenter)
                .windowInsetsPadding(
                    if (applyBottomSystemBarInset) {
                        WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)
                    } else {
                        WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal)
                    },
                )
                .onSizeChanged { bottomStackHeightPx = it.height }
                .padding(horizontal = 14.dp, vertical = 14.dp),
        ) {
            val cooldown = uiState.cooldownRemainingSeconds
            val canLocate = uiState.canPollNow && !uiState.isBusy && cooldown <= 0
            val selectedDeviceId = uiState.selectedDeviceId
            val isRinging = selectedDeviceId != null && uiState.ringingDeviceId == selectedDeviceId
            val isSoundBusy = selectedDeviceId != null && uiState.soundBusyDeviceId == selectedDeviceId
            val canToggleSound = selectedDeviceId != null && uiState.soundBusyDeviceId == null &&
                uiState.connectionState != ConnectionState.LOADING &&
                uiState.connectionState != ConnectionState.DISCONNECTED &&
                uiState.connectionState != ConnectionState.AUTHENTICATION_REQUIRED &&
                uiState.connectionState != ConnectionState.CREDENTIALS_LOCKED

            MapHeroCard(
                deviceName = uiState.selectedDevice?.name,
                sighting = activeSighting,
                mappedLat = matchingPlace?.latitude,
                mappedLon = matchingPlace?.longitude,
                nowMs = nowMs,
                hasDevice = selectedDeviceId != null,
                canLocate = canLocate,
                isLocating = uiState.isBusy,
                cooldownSeconds = cooldown,
                isRinging = isRinging,
                isSoundBusy = isSoundBusy,
                canToggleSound = canToggleSound,
                onLocateNow = onLocateNow,
                onToggleSound = {
                    val id = selectedDeviceId ?: return@MapHeroCard
                    if (isRinging) onStopSound(id) else onStartSound(id)
                },
                onOpenHistory = { showHistorySheet = true },
                onDetails = {
                    activeSighting?.let(onOpenSightingDetails)
                },
                onOpenMaps = { lat, lon, label ->
                    val ok = openCoordinatesInMaps(context, lat, lon, label)
                    if (!ok) onOpenMapsError("No maps app is available on this device.")
                },
                modifier = Modifier.onSizeChanged { compactCardHeightPx = it.height },
            )
        }
    }

    if (showDevicePicker) {
        DevicePickerSheet(
            devices = uiState.devices,
            selectedDeviceId = uiState.selectedDeviceId,
            latestSightings = uiState.deviceLatestSightings,
            nowMs = nowMs,
            onSelect = onSelectDevice,
            onDismiss = { showDevicePicker = false },
        )
    }

    if (showHistorySheet) {
        MapHistorySheet(
            deviceName = uiState.selectedDevice?.name,
            historyWindow = uiState.historyWindow,
            groups = uiState.filteredGroups,
            latestObservation = uiState.latestObservation,
            selectedSightingId = activeSighting?.id,
            nowMs = nowMs,
            onSetHistoryWindow = onSetHistoryWindow,
            onSelectSightingOnMap = { sighting ->
                onSelectSighting(sighting.id)
                val targetPlace = sighting.semanticLabel?.let { label ->
                    uiState.semanticPlaces.firstOrNull {
                        it.label.equals(label, ignoreCase = true) &&
                            (it.deviceId == null || it.deviceId == sighting.deviceId)
                    }
                }
                val lat = sighting.latitude ?: targetPlace?.latitude
                val lon = sighting.longitude ?: targetPlace?.longitude
                val map = mapRef
                if (map != null && loadedStyleUrl != null && lat != null && lon != null) {
                    val zoom = maxOf(map.cameraPosition.zoom, 15.5).coerceAtMost(17.5)
                    val update = CameraUpdateFactory.newLatLngZoom(LatLng(lat, lon), zoom)
                    if (reducedMotion) map.moveCamera(update) else map.animateCamera(update, 360)
                }
            },
            onOpenSightingDetails = onOpenSightingDetails,
            onOpenFullHistory = onOpenHistoryTab,
            onDismiss = { showHistorySheet = false },
        )
    }
}

@Composable
private fun MapHeroCard(
    deviceName: String?,
    sighting: Sighting?,
    mappedLat: Double?,
    mappedLon: Double?,
    nowMs: Long,
    hasDevice: Boolean,
    canLocate: Boolean,
    isLocating: Boolean,
    cooldownSeconds: Int,
    isRinging: Boolean,
    isSoundBusy: Boolean,
    canToggleSound: Boolean,
    onLocateNow: () -> Unit,
    onToggleSound: () -> Unit,
    onOpenHistory: () -> Unit,
    onDetails: () -> Unit,
    onOpenMaps: (Double, Double, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = TagTrailThemeTokens.palette
    val lat = sighting?.latitude ?: mappedLat
    val lon = sighting?.longitude ?: mappedLon

    val locationTitle = when {
        sighting == null -> deviceName ?: "No tracker selected"
        !sighting.semanticLabel.isNullOrBlank() -> sighting.semanticLabel.orEmpty()
        sighting.latitude != null && sighting.longitude != null ->
            Formatters.coordinates(sighting.latitude!!, sighting.longitude!!)
        else -> "Location unavailable"
    }

    val subtitle = when {
        sighting == null && deviceName == null -> "Discover trackers in Trackers or tap Locate Now."
        sighting == null -> "No sightings yet. Tap Locate Now to check Find Hub."
        else -> buildString {
            append(Formatters.relativeTime(sighting.effectiveTimeMs, nowMs))
            sighting.accuracy?.let { meters ->
                Formatters.accuracy(meters)?.let { formatted ->
                    append(" · ")
                    append(formatted)
                }
            }
            if (sighting.kind == SightingKind.SEMANTIC) {
                append(" · Semantic")
            }
        }
    }

    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.large,
        color = palette.surface.copy(alpha = 0.97f),
        border = BorderStroke(1.dp, palette.border),
        tonalElevation = 0.dp,
        shadowElevation = 1.dp,
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            // Summary header — tap directly for full sighting details
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .then(if (sighting != null) Modifier.clickable(onClick = onDetails) else Modifier)
                    .padding(start = 16.dp, end = 6.dp, top = 10.dp, bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        text = locationTitle,
                        style = MaterialTheme.typography.titleSmall.copy(
                            fontFeatureSettings = if (sighting != null && sighting.semanticLabel.isNullOrBlank()) "tnum" else null,
                        ),
                        color = palette.ink,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                        color = palette.inkSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                if (lat != null && lon != null && sighting != null) {
                    IconButton(
                        onClick = { onOpenMaps(lat, lon, deviceName ?: locationTitle) },
                        modifier = Modifier.size(48.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.OpenInNew,
                            contentDescription = "Open in Maps",
                            tint = palette.inkSecondary,
                            modifier = Modifier.size(20.dp),
                        )
                    }
                }

                if (hasDevice) {
                    IconButton(
                        onClick = onOpenHistory,
                        modifier = Modifier.size(48.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.History,
                            contentDescription = "Recent history",
                            tint = palette.inkSecondary,
                            modifier = Modifier.size(20.dp),
                        )
                    }
                }
            }

            HorizontalDivider(thickness = 1.dp, color = palette.border)

            // Primary calm action row: Locate Now + Play/Stop Sound
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val locateLabel = when {
                    isLocating -> "Locating…"
                    cooldownSeconds > 0 -> "Wait ${cooldownSeconds}s"
                    else -> "Locate Now"
                }
                Button(
                    onClick = {
                        if (canLocate) onLocateNow()
                    },
                    enabled = canLocate,
                    shape = RoundedCornerShape(10.dp),
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = palette.accent,
                        contentColor = palette.onAccent,
                        disabledContainerColor = palette.surfaceSubtle,
                        disabledContentColor = palette.inkMuted,
                    ),
                    modifier = Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .semantics {
                            if (!canLocate) {
                                disabled()
                                stateDescription = when {
                                    isLocating -> "Locating in progress"
                                    cooldownSeconds > 0 -> "Cooling down, $cooldownSeconds seconds remaining"
                                    else -> "Unavailable"
                                }
                            }
                        },
                ) {
                    if (isLocating) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = palette.inkMuted,
                        )
                    } else {
                        Icon(
                            imageVector = Icons.Outlined.MyLocation,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(
                        text = locateLabel,
                        style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                val soundLabel = when {
                    isSoundBusy -> "Updating…"
                    isRinging -> "Stop Sound"
                    else -> "Play Sound"
                }
                val soundContainer = if (isRinging) palette.accent else palette.accentSoft
                val soundContent = if (isRinging) palette.onAccent else palette.accent
                val soundBorder = if (isRinging) {
                    BorderStroke(1.dp, palette.accent)
                } else {
                    BorderStroke(1.dp, if (canToggleSound) palette.accent.copy(alpha = 0.28f) else palette.border)
                }
                FilledTonalButton(
                    onClick = onToggleSound,
                    enabled = canToggleSound && !isSoundBusy,
                    shape = RoundedCornerShape(10.dp),
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 10.dp),
                    border = soundBorder,
                    colors = ButtonDefaults.filledTonalButtonColors(
                        containerColor = soundContainer,
                        contentColor = soundContent,
                        disabledContainerColor = palette.surfaceSubtle,
                        disabledContentColor = palette.inkMuted,
                    ),
                    modifier = Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp),
                ) {
                    if (isSoundBusy) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = soundContent,
                        )
                    } else {
                        Icon(
                            imageVector = if (isRinging) Icons.Rounded.Stop else Icons.Outlined.VolumeUp,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(
                        text = soundLabel,
                        style = MaterialTheme.typography.labelLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

private fun ensureTagTrailLayers(
    style: Style,
    accentColor: Int,
    surfaceColor: Int,
    warningColor: Int,
    inkColor: Int,
    historyStrokeColor: Int,
) {
    if (style.getSource(SRC_TRAILS) == null) {
        style.addSource(GeoJsonSource(SRC_TRAILS, FeatureCollection.fromFeatures(emptyArray())))
    }
    if (style.getSource(SRC_PLACES) == null) {
        style.addSource(GeoJsonSource(SRC_PLACES, FeatureCollection.fromFeatures(emptyArray())))
    }
    if (style.getSource(SRC_POINTS) == null) {
        style.addSource(GeoJsonSource(SRC_POINTS, FeatureCollection.fromFeatures(emptyArray())))
    }

    if (style.getLayer(LAYER_TRAILS) == null) {
        style.addLayer(
            LineLayer(LAYER_TRAILS, SRC_TRAILS).withProperties(
                PropertyFactory.lineColor(accentColor),
                PropertyFactory.lineWidth(3f),
                PropertyFactory.lineOpacity(0.85f),
                PropertyFactory.lineCap(Property.LINE_CAP_ROUND),
                PropertyFactory.lineJoin(Property.LINE_JOIN_ROUND),
            ),
        )
    } else {
        style.getLayerAs<LineLayer>(LAYER_TRAILS)?.setProperties(
            PropertyFactory.lineColor(accentColor),
        )
    }

    if (style.getLayer(LAYER_PLACES) == null) {
        style.addLayer(
            CircleLayer(LAYER_PLACES, SRC_PLACES).withProperties(
                PropertyFactory.circleRadius(6.5f),
                PropertyFactory.circleColor(surfaceColor),
                PropertyFactory.circleStrokeWidth(2.5f),
                PropertyFactory.circleStrokeColor(warningColor),
            ),
        )
    } else {
        style.getLayerAs<CircleLayer>(LAYER_PLACES)?.setProperties(
            PropertyFactory.circleColor(surfaceColor),
            PropertyFactory.circleStrokeColor(warningColor),
        )
    }

    if (style.getLayer(LAYER_PLACES_LABELS) == null) {
        style.addLayer(
            SymbolLayer(LAYER_PLACES_LABELS, SRC_PLACES).withProperties(
                PropertyFactory.textField(Expression.get(PROP_PLACE_LABEL)),
                PropertyFactory.textFont(arrayOf("Open Sans Semibold", "Open Sans Regular", "Noto Sans Regular")),
                PropertyFactory.textSize(12f),
                PropertyFactory.textAnchor(Property.TEXT_ANCHOR_TOP),
                PropertyFactory.textOffset(arrayOf(0f, 0.85f)),
                PropertyFactory.textColor(inkColor),
                PropertyFactory.textHaloColor(surfaceColor),
                PropertyFactory.textHaloWidth(1.8f),
                PropertyFactory.textOptional(true),
            ),
        )
    } else {
        style.getLayerAs<SymbolLayer>(LAYER_PLACES_LABELS)?.setProperties(
            PropertyFactory.textColor(inkColor),
            PropertyFactory.textHaloColor(surfaceColor),
        )
    }

    if (style.getLayer(LAYER_HISTORY_POINTS) == null) {
        style.addLayer(
            CircleLayer(LAYER_HISTORY_POINTS, SRC_POINTS)
                .withFilter(Expression.eq(Expression.get(PROP_SELECTED), Expression.literal(false)))
                .withProperties(
                    PropertyFactory.circleRadius(4.8f),
                    PropertyFactory.circleColor(accentColor),
                    PropertyFactory.circleStrokeWidth(1.5f),
                    PropertyFactory.circleStrokeColor(historyStrokeColor),
                ),
        )
    } else {
        style.getLayerAs<CircleLayer>(LAYER_HISTORY_POINTS)?.setProperties(
            PropertyFactory.circleColor(accentColor),
            PropertyFactory.circleStrokeColor(historyStrokeColor),
        )
    }

    if (style.getLayer(LAYER_SELECTED_POINT) == null) {
        style.addLayer(
            CircleLayer(LAYER_SELECTED_POINT, SRC_POINTS)
                .withFilter(Expression.eq(Expression.get(PROP_SELECTED), Expression.literal(true)))
                .withProperties(
                    PropertyFactory.circleRadius(8.2f),
                    PropertyFactory.circleColor(accentColor),
                    PropertyFactory.circleStrokeWidth(3f),
                    PropertyFactory.circleStrokeColor(historyStrokeColor),
                ),
        )
    } else {
        style.getLayerAs<CircleLayer>(LAYER_SELECTED_POINT)?.setProperties(
            PropertyFactory.circleColor(accentColor),
            PropertyFactory.circleStrokeColor(historyStrokeColor),
        )
    }
}

private fun updateTagTrailGeoJson(
    style: Style,
    trailSegments: List<List<Sighting>>,
    observations: List<Sighting>,
    selectedSightingId: String?,
    semanticPlaces: List<SemanticPlace>,
    selectedDeviceId: String?,
) {
    val lineFeatures = trailSegments.mapNotNull { segment ->
        val points = segment.mapNotNull { sighting ->
            val lat = sighting.latitude ?: return@mapNotNull null
            val lon = sighting.longitude ?: return@mapNotNull null
            Point.fromLngLat(lon, lat)
        }
        if (points.size < 2) return@mapNotNull null
        Feature.fromGeometry(LineString.fromLngLats(points))
    }

    val pointFeatures = observations.mapNotNull { sighting ->
        if (sighting.kind != SightingKind.GEOGRAPHIC) return@mapNotNull null
        val lat = sighting.latitude ?: return@mapNotNull null
        val lon = sighting.longitude ?: return@mapNotNull null
        Feature.fromGeometry(Point.fromLngLat(lon, lat)).apply {
            addStringProperty(PROP_SIGHTING_ID, sighting.id)
            addBooleanProperty(PROP_SELECTED, sighting.id == selectedSightingId)
        }
    }

    val placeFeatures = semanticPlaces
        .filter { it.deviceId == null || it.deviceId == selectedDeviceId }
        .map { place ->
            Feature.fromGeometry(Point.fromLngLat(place.longitude, place.latitude)).apply {
                addStringProperty(PROP_PLACE_ID, place.id)
                addStringProperty(PROP_PLACE_LABEL, place.label)
            }
        }

    style.getSourceAs<GeoJsonSource>(SRC_TRAILS)
        ?.setGeoJson(FeatureCollection.fromFeatures(lineFeatures))
    style.getSourceAs<GeoJsonSource>(SRC_POINTS)
        ?.setGeoJson(FeatureCollection.fromFeatures(pointFeatures))
    style.getSourceAs<GeoJsonSource>(SRC_PLACES)
        ?.setGeoJson(FeatureCollection.fromFeatures(placeFeatures))
}

private fun collectMapLatLngs(
    observations: List<Sighting>,
    latestObservation: Sighting?,
    semanticPlaces: List<SemanticPlace>,
    selectedDeviceId: String?,
): List<LatLng> {
    val geo = observations.mapNotNull { sighting ->
        val lat = sighting.latitude ?: return@mapNotNull null
        val lon = sighting.longitude ?: return@mapNotNull null
        LatLng(lat, lon)
    }.toMutableList()

    if (geo.isEmpty() && latestObservation != null) {
        val lat = latestObservation.latitude
        val lon = latestObservation.longitude
        if (lat != null && lon != null) {
            geo.add(LatLng(lat, lon))
        }
    }

    if (geo.isEmpty()) {
        semanticPlaces
            .filter { it.deviceId == null || it.deviceId == selectedDeviceId }
            .forEach { geo.add(LatLng(it.latitude, it.longitude)) }
    }

    return geo
}
