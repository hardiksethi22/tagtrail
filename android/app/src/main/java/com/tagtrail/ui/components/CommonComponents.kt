package com.tagtrail.ui.components

import android.content.ContentResolver
import android.net.Uri
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Backpack
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.CreditCard
import androidx.compose.material.icons.outlined.DirectionsBike
import androidx.compose.material.icons.outlined.DirectionsCar
import androidx.compose.material.icons.outlined.Headphones
import androidx.compose.material.icons.outlined.Key
import androidx.compose.material.icons.outlined.LaptopMac
import androidx.compose.material.icons.outlined.Luggage
import androidx.compose.material.icons.outlined.Pets
import androidx.compose.material.icons.outlined.PhoneAndroid
import androidx.compose.material.icons.outlined.Radar
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextFieldColors
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.tagtrail.core.ConnectionState
import com.tagtrail.ui.theme.TagTrailThemeTokens
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.delay

const val MAX_SECRETS_JSON_BYTES = 512 * 1024

/**
 * Reads UTF-8 text from a document URI with a strict byte ceiling to prevent unbounded allocations.
 */
fun readBoundedUtf8Text(
    resolver: ContentResolver,
    uri: Uri,
    maxBytes: Int = MAX_SECRETS_JSON_BYTES,
): String {
    return resolver.openInputStream(uri)?.use { input ->
        val buffer = ByteArray(8 * 1024)
        val out = ByteArrayOutputStream()
        var total = 0
        while (true) {
            val read = input.read(buffer)
            if (read <= 0) break
            total += read
            if (total > maxBytes) {
                error("Selected file is too large (max ${maxBytes / 1024} KB).")
            }
            out.write(buffer, 0, read)
        }
        out.toString(Charsets.UTF_8.name())
    } ?: error("Could not open the selected file.")
}

/**
 * Shared ticking clock (every 30s) so relative timestamps stay current without churning frames.
 */
@Composable
fun rememberNowEpochMs(intervalMs: Long = 30_000L): Long {
    var nowMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(intervalMs) {
        while (true) {
            delay(intervalMs)
            nowMs = System.currentTimeMillis()
        }
    }
    return nowMs
}

@Composable
fun calmSwitchColors() = TagTrailThemeTokens.palette.let { palette ->
    SwitchDefaults.colors(
        checkedThumbColor = palette.onAccent,
        checkedTrackColor = palette.accent,
        checkedBorderColor = palette.accent,
        uncheckedThumbColor = palette.inkMuted,
        uncheckedTrackColor = palette.surfaceSubtle,
        uncheckedBorderColor = palette.borderStrong,
        disabledCheckedThumbColor = palette.surface,
        disabledCheckedTrackColor = palette.accent.copy(alpha = 0.4f),
        disabledCheckedBorderColor = Color.Transparent,
        disabledUncheckedThumbColor = palette.inkMuted.copy(alpha = 0.5f),
        disabledUncheckedTrackColor = palette.surfaceSubtle,
        disabledUncheckedBorderColor = palette.border,
    )
}

@Composable
fun calmTextFieldColors(): TextFieldColors = TagTrailThemeTokens.palette.let { palette ->
    OutlinedTextFieldDefaults.colors(
        focusedContainerColor = palette.surfaceSubtle,
        unfocusedContainerColor = palette.surfaceSubtle,
        focusedBorderColor = palette.accent,
        unfocusedBorderColor = palette.border,
        errorBorderColor = palette.statusError,
        focusedLabelColor = palette.accent,
        unfocusedLabelColor = palette.inkSecondary,
        cursorColor = palette.accent,
        focusedTextColor = palette.ink,
        unfocusedTextColor = palette.ink,
        focusedPlaceholderColor = palette.inkMuted,
        unfocusedPlaceholderColor = palette.inkMuted,
        focusedLeadingIconColor = palette.inkMuted,
        unfocusedLeadingIconColor = palette.inkMuted,
        focusedTrailingIconColor = palette.inkMuted,
        unfocusedTrailingIconColor = palette.inkMuted,
    )
}

@Composable
fun CalmFilterChip(
    selected: Boolean,
    onClick: () -> Unit,
    label: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    tabularNums: Boolean = false,
) {
    val palette = TagTrailThemeTokens.palette
    FilterChip(
        selected = selected,
        onClick = onClick,
        enabled = enabled,
        modifier = modifier.heightIn(min = 48.dp),
        shape = CircleShape,
        label = {
            Text(
                text = label,
                style = if (tabularNums) {
                    MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum")
                } else {
                    MaterialTheme.typography.labelMedium
                },
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        },
        colors = FilterChipDefaults.filterChipColors(
            containerColor = palette.surface,
            labelColor = palette.inkSecondary,
            iconColor = palette.inkMuted,
            selectedContainerColor = palette.accentSoft,
            selectedLabelColor = palette.accent,
            selectedLeadingIconColor = palette.accent,
            disabledContainerColor = palette.surfaceSubtle,
            disabledLabelColor = palette.inkMuted,
            disabledSelectedContainerColor = palette.surfaceSubtle,
        ),
        border = FilterChipDefaults.filterChipBorder(
            enabled = enabled,
            selected = selected,
            borderColor = palette.border,
            selectedBorderColor = palette.accent.copy(alpha = 0.45f),
            disabledBorderColor = palette.border,
            disabledSelectedBorderColor = palette.border,
            borderWidth = 1.dp,
            selectedBorderWidth = 1.dp,
        ),
    )
}

/**
 * Minimalist TagTrail vector mark matching the adaptive launcher icon.
 */
@Composable
fun TagTrailBrandMark(
    modifier: Modifier = Modifier,
    size: Dp = 56.dp,
) {
    val containerColor = Color(0xFF1D4E89)
    val markColor = Color(0xFFFCFBFA)
    Surface(
        modifier = modifier.size(size),
        shape = RoundedCornerShape(size * 0.27f),
        color = containerColor,
        tonalElevation = 0.dp,
    ) {
        Canvas(modifier = Modifier.size(size)) {
            val w = this.size.width
            val h = this.size.height

            // Subtle breadcrumb arc leading into the pin
            val arcPath = Path().apply {
                moveTo(w * 0.25f, h * 0.72f)
                cubicTo(w * 0.36f, h * 0.80f, w * 0.48f, h * 0.76f, w * 0.56f, h * 0.65f)
            }
            drawPath(
                path = arcPath,
                color = markColor.copy(alpha = 0.68f),
                style = Stroke(width = w * 0.05f, cap = StrokeCap.Round),
            )

            // Origin trail dot
            drawCircle(
                color = markColor,
                radius = w * 0.048f,
                center = Offset(w * 0.25f, h * 0.72f),
            )

            // Minimalist pin silhouette with even-odd inner aperture
            val pinPath = Path().apply {
                fillType = PathFillType.EvenOdd
                moveTo(w * 0.56f, h * 0.20f)
                cubicTo(w * 0.44f, h * 0.20f, w * 0.35f, h * 0.29f, w * 0.35f, h * 0.41f)
                cubicTo(w * 0.35f, h * 0.55f, w * 0.56f, h * 0.68f, w * 0.56f, h * 0.68f)
                cubicTo(w * 0.56f, h * 0.68f, w * 0.77f, h * 0.55f, w * 0.77f, h * 0.41f)
                cubicTo(w * 0.77f, h * 0.29f, w * 0.68f, h * 0.20f, w * 0.56f, h * 0.20f)
                close()
                addOval(
                    androidx.compose.ui.geometry.Rect(
                        left = w * 0.48f,
                        top = h * 0.33f,
                        right = w * 0.64f,
                        bottom = h * 0.49f,
                    ),
                )
            }
            drawPath(path = pinPath, color = markColor)
        }
    }
}

@Composable
fun connectionStatusColor(state: ConnectionState): Color {
    val palette = TagTrailThemeTokens.palette
    return when (state) {
        ConnectionState.READY -> palette.statusSuccess
        ConnectionState.POLLING, ConnectionState.LOADING -> palette.accent
        ConnectionState.OFFLINE, ConnectionState.RATE_LIMITED -> palette.statusWarning
        ConnectionState.AUTHENTICATION_REQUIRED,
        ConnectionState.CREDENTIALS_LOCKED,
        ConnectionState.ERROR,
        -> palette.statusError
        ConnectionState.DISCONNECTED -> palette.inkMuted
    }
}

fun connectionStatusLabel(state: ConnectionState): String = when (state) {
    ConnectionState.LOADING -> "Connecting"
    ConnectionState.DISCONNECTED -> "Not connected"
    ConnectionState.READY -> "Ready"
    ConnectionState.POLLING -> "Locating"
    ConnectionState.AUTHENTICATION_REQUIRED -> "Sign in required"
    ConnectionState.CREDENTIALS_LOCKED -> "Keys locked"
    ConnectionState.RATE_LIMITED -> "Cooling down"
    ConnectionState.OFFLINE -> "Offline"
    ConnectionState.ERROR -> "Error"
}

/**
 * Crisp status indicator dot. Pulses gently only during active polling when animations are enabled.
 */
@Composable
fun StatusDot(
    state: ConnectionState,
    modifier: Modifier = Modifier,
    size: Dp = 8.dp,
) {
    val color = connectionStatusColor(state)
    val reducedMotion = TagTrailThemeTokens.reducedMotion
    val shouldPulse = !reducedMotion &&
        (state == ConnectionState.POLLING || state == ConnectionState.LOADING)

    val dotAlpha = if (shouldPulse) {
        val transition = rememberInfiniteTransition(label = "statusPulse")
        val anim by transition.animateFloat(
            initialValue = 1f,
            targetValue = 0.35f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 750, easing = FastOutSlowInEasing),
                repeatMode = RepeatMode.Reverse,
            ),
            label = "statusDotAlpha",
        )
        anim
    } else {
        1f
    }

    Box(
        modifier = modifier
            .size(size)
            .alpha(dotAlpha)
            .clip(CircleShape)
            .background(color),
    )
}

@Composable
fun ConnectionBadge(
    state: ConnectionState,
    modifier: Modifier = Modifier,
    overrideLabel: String? = null,
) {
    val palette = TagTrailThemeTokens.palette
    val label = overrideLabel ?: connectionStatusLabel(state)
    Surface(
        modifier = modifier.semantics {
            contentDescription = "Connection status: $label"
        },
        shape = CircleShape,
        color = palette.surfaceSubtle,
        border = BorderStroke(1.dp, palette.border),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            StatusDot(state = state, size = 7.dp)
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall,
                color = palette.inkSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

fun trackerIconForName(deviceName: String): ImageVector {
    val lower = deviceName.lowercase()
    return when {
        lower.contains("key") -> Icons.Outlined.Key
        lower.contains("wallet") || lower.contains("card") -> Icons.Outlined.CreditCard
        lower.contains("luggage") || lower.contains("suitcase") -> Icons.Outlined.Luggage
        lower.contains("backpack") || lower.contains("bag") -> Icons.Outlined.Backpack
        lower.contains("bike") || lower.contains("bicycle") || lower.contains("scooter") ->
            Icons.Outlined.DirectionsBike
        lower.contains("bud") || lower.contains("ear") || lower.contains("pod") ||
            lower.contains("headphone") -> Icons.Outlined.Headphones
        lower.contains("car") || lower.contains("auto") || lower.contains("vehicle") ->
            Icons.Outlined.DirectionsCar
        lower.contains("dog") || lower.contains("cat") || lower.contains("pet") ||
            lower.contains("collar") -> Icons.Outlined.Pets
        lower.contains("laptop") || lower.contains("mac") || lower.contains("book") ->
            Icons.Outlined.LaptopMac
        lower.contains("phone") || lower.contains("pixel") || lower.contains("galaxy") ->
            Icons.Outlined.PhoneAndroid
        else -> Icons.Outlined.Radar
    }
}

@Composable
fun TrackerGlyph(
    deviceName: String,
    active: Boolean,
    modifier: Modifier = Modifier,
    size: Dp = 40.dp,
) {
    val palette = TagTrailThemeTokens.palette
    val container = if (active) palette.accentSoft else palette.surfaceSubtle
    val tint = if (active) palette.accent else palette.inkMuted

    Box(
        modifier = modifier
            .size(size)
            .clip(CircleShape)
            .background(container),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = trackerIconForName(deviceName),
            contentDescription = null,
            tint = tint,
            modifier = Modifier.size(size * 0.5f),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun EmptyStateCard(
    icon: ImageVector,
    title: String,
    body: String,
    modifier: Modifier = Modifier,
    iconTint: Color = TagTrailThemeTokens.palette.inkMuted,
    primaryActionLabel: String? = null,
    onPrimaryAction: (() -> Unit)? = null,
    primaryActionEnabled: Boolean = true,
    secondaryActionLabel: String? = null,
    onSecondaryAction: (() -> Unit)? = null,
) {
    val palette = TagTrailThemeTokens.palette
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.large,
        color = palette.surface,
        border = BorderStroke(1.dp, palette.border),
        tonalElevation = 0.dp,
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 24.dp, vertical = 28.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
                Surface(
                shape = RoundedCornerShape(12.dp),
                color = palette.surfaceSubtle,
                border = BorderStroke(1.dp, palette.border),
                tonalElevation = 0.dp,
            ) {
                Box(
                    modifier = Modifier.size(48.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = icon,
                        contentDescription = null,
                        tint = iconTint,
                        modifier = Modifier.size(24.dp),
                    )
                }
            }
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                color = palette.ink,
                textAlign = TextAlign.Center,
            )
            Text(
                text = body,
                style = MaterialTheme.typography.bodyMedium,
                color = palette.inkSecondary,
                textAlign = TextAlign.Center,
            )
            if (primaryActionLabel != null && onPrimaryAction != null) {
                Spacer(modifier = Modifier.height(4.dp))
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Button(
                        onClick = onPrimaryAction,
                        enabled = primaryActionEnabled,
                        shape = RoundedCornerShape(10.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = palette.accent,
                            contentColor = palette.onAccent,
                            disabledContainerColor = palette.surfaceSubtle,
                            disabledContentColor = palette.inkMuted,
                        ),
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) {
                        Text(primaryActionLabel)
                    }
                    if (secondaryActionLabel != null && onSecondaryAction != null) {
                        OutlinedButton(
                            onClick = onSecondaryAction,
                            shape = RoundedCornerShape(10.dp),
                            colors = ButtonDefaults.outlinedButtonColors(
                                contentColor = palette.ink,
                            ),
                            modifier = Modifier.heightIn(min = 48.dp),
                            border = BorderStroke(1.dp, palette.border),
                        ) {
                            Text(secondaryActionLabel)
                        }
                    }
                }
            }
        }
    }
}

/**
 * Tabular-numeral coordinate readout with one-tap clipboard copy.
 */
@Composable
fun CoordinateText(
    text: String,
    modifier: Modifier = Modifier,
    color: Color = TagTrailThemeTokens.palette.ink,
    copyValue: String = text,
    showCopyAction: Boolean = true,
) {
    val palette = TagTrailThemeTokens.palette
    val clipboard = LocalClipboardManager.current
    var copied by remember(copyValue) { mutableStateOf(false) }

    LaunchedEffect(copied) {
        if (copied) {
            delay(1600)
            copied = false
        }
    }

    Row(
        modifier = modifier
            .clip(RoundedCornerShape(8.dp))
            .then(
                if (showCopyAction) {
                    Modifier.clickable(onClickLabel = "Copy coordinates") {
                        clipboard.setText(AnnotatedString(copyValue))
                        copied = true
                    }
                } else {
                    Modifier
                },
            )
            .heightIn(min = if (showCopyAction) 48.dp else 0.dp)
            .padding(horizontal = if (showCopyAction) 6.dp else 0.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
            color = color,
            modifier = Modifier.weight(1f, fill = false),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        if (showCopyAction) {
            Icon(
                imageVector = if (copied) Icons.Rounded.Check else Icons.Outlined.ContentCopy,
                contentDescription = if (copied) "Copied" else "Copy coordinates",
                tint = if (copied) palette.accent else palette.inkMuted,
                modifier = Modifier.size(16.dp),
            )
        }
    }
}

/**
 * Subtle inline progress strip displaying live Find Hub poll / connection stages.
 */
@Composable
fun StageProgressBanner(
    visible: Boolean,
    message: String?,
    modifier: Modifier = Modifier,
    onCancel: (() -> Unit)? = null,
) {
    val palette = TagTrailThemeTokens.palette
    val reducedMotion = TagTrailThemeTokens.reducedMotion

    AnimatedVisibility(
        visible = visible,
        modifier = modifier,
        enter = if (reducedMotion) fadeIn(tween(0)) else fadeIn(tween(160)) + expandVertically(tween(200)),
        exit = if (reducedMotion) fadeOut(tween(0)) else fadeOut(tween(130)) + shrinkVertically(tween(160)),
    ) {
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .semantics { liveRegion = LiveRegionMode.Polite },
            shape = MaterialTheme.shapes.medium,
            color = palette.surface,
            border = BorderStroke(1.dp, palette.border),
            tonalElevation = 0.dp,
        ) {
            Row(
                modifier = Modifier.padding(start = 14.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                CircularProgressIndicator(
                    modifier = Modifier.size(16.dp),
                    strokeWidth = 2.dp,
                    color = palette.accent,
                    trackColor = palette.accentSoft,
                )
                Text(
                    text = message?.takeIf { it.isNotBlank() } ?: "Working…",
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.inkSecondary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (onCancel != null) {
                    TextButton(
                        onClick = onCancel,
                        modifier = Modifier.heightIn(min = 48.dp),
                    ) {
                        Text("Cancel")
                    }
                } else {
                    Spacer(modifier = Modifier.width(8.dp))
                }
            }
        }
    }
}

@Composable
fun InlineNoticeBanner(
    message: String,
    isError: Boolean,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
    onDismiss: (() -> Unit)? = null,
) {
    val palette = TagTrailThemeTokens.palette
    val containerColor = if (isError) MaterialTheme.colorScheme.errorContainer else palette.accentSoft
    val contentColor = if (isError) MaterialTheme.colorScheme.onErrorContainer else palette.ink
    val iconTint = if (isError) palette.statusError else palette.accent
    val borderColor = if (isError) palette.statusError.copy(alpha = 0.28f) else palette.accent.copy(alpha = 0.22f)

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .semantics { liveRegion = LiveRegionMode.Polite },
        shape = MaterialTheme.shapes.medium,
        color = containerColor,
        border = BorderStroke(1.dp, borderColor),
        tonalElevation = 0.dp,
    ) {
        Row(
            modifier = Modifier.padding(
                start = 14.dp,
                end = if (onDismiss != null || actionLabel != null) 4.dp else 14.dp,
                top = 8.dp,
                bottom = 8.dp,
            ),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (leadingIcon != null) {
                Icon(
                    imageVector = leadingIcon,
                    contentDescription = null,
                    tint = iconTint,
                    modifier = Modifier.size(18.dp),
                )
            }
            Text(
                text = message,
                style = MaterialTheme.typography.bodySmall,
                color = contentColor,
                modifier = Modifier.weight(1f),
            )
            if (actionLabel != null && onAction != null) {
                TextButton(
                    onClick = onAction,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(actionLabel)
                }
            }
            if (onDismiss != null) {
                IconButton(
                    onClick = onDismiss,
                    modifier = Modifier.size(48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = "Dismiss message",
                        tint = contentColor,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }
}
