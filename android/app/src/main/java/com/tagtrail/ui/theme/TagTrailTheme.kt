package com.tagtrail.ui.theme

import android.animation.ValueAnimator
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Immutable
data class TagTrailPalette(
    val canvas: Color,
    val surface: Color,
    val surfaceSubtle: Color,
    val border: Color,
    val borderStrong: Color,
    val ink: Color,
    val inkSecondary: Color,
    val inkMuted: Color,
    val accent: Color,
    val onAccent: Color,
    val accentSoft: Color,
    val statusSuccess: Color,
    val statusWarning: Color,
    val statusError: Color,
    val onStatusError: Color,
    val warningBadgeInk: Color,
    val warningBadgeFill: Color,
    val warningBadgeBorder: Color,
    val landmark: Color,
    val landmarkSoft: Color,
    val landmarkBorder: Color,
    val isDark: Boolean,
)

// Survey Atlas — Vellum & Survey Ink
private val LightPalette = TagTrailPalette(
    canvas = Color(0xFFF4F2ED),
    surface = Color(0xFFFCFBFA),
    surfaceSubtle = Color(0xFFEAE7E0),
    border = Color(0xFFD7D2C8),
    borderStrong = Color(0xFFBDB6A9),
    ink = Color(0xFF171816),
    inkSecondary = Color(0xFF474A44),
    inkMuted = Color(0xFF5A5E56),
    accent = Color(0xFF1D4E89),
    onAccent = Color(0xFFFCFBFA),
    accentSoft = Color(0xFFE6EEF8),
    statusSuccess = Color(0xFF1E6B45),
    statusWarning = Color(0xFF8F530C),
    statusError = Color(0xFFAC2628),
    onStatusError = Color(0xFFFFFFFF),
    warningBadgeInk = Color(0xFF7A4508),
    warningBadgeFill = Color(0xFFFBF0DC),
    warningBadgeBorder = Color(0x4DC27A1C), // 30% alpha
    landmark = Color(0xFF8A4B24),
    landmarkSoft = Color(0xFFF6EAE2),
    landmarkBorder = Color(0x478A4B24), // 28% alpha
    isDark = false,
)

// Survey Atlas — Obsidian Chartroom
private val DarkPalette = TagTrailPalette(
    canvas = Color(0xFF121311),
    surface = Color(0xFF1B1C19),
    surfaceSubtle = Color(0xFF242621),
    border = Color(0xFF31342E),
    borderStrong = Color(0xFF454840),
    ink = Color(0xFFF2F0EA),
    inkSecondary = Color(0xFFADAEA5),
    inkMuted = Color(0xFF94978D),
    accent = Color(0xFF78AEFF),
    onAccent = Color(0xFF091830),
    accentSoft = Color(0xFF192638),
    statusSuccess = Color(0xFF5BC68D),
    statusWarning = Color(0xFFEAB352),
    statusError = Color(0xFFF27975),
    onStatusError = Color(0xFF1F0706),
    warningBadgeInk = Color(0xFFF0BF6A),
    warningBadgeFill = Color(0xFF2B2212),
    warningBadgeBorder = Color(0x47EAB352), // 28% alpha
    landmark = Color(0xFFE09A6A),
    landmarkSoft = Color(0xFF2C2017),
    landmarkBorder = Color(0x4DE09A6A), // 30% alpha
    isDark = true,
)

private val LightColorScheme: ColorScheme = lightColorScheme(
    primary = LightPalette.accent,
    onPrimary = LightPalette.onAccent,
    primaryContainer = LightPalette.accentSoft,
    onPrimaryContainer = Color(0xFF12345E),
    secondary = Color(0xFF474A44),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = LightPalette.surfaceSubtle,
    onSecondaryContainer = LightPalette.ink,
    tertiary = LightPalette.statusWarning,
    onTertiary = Color(0xFFFFFFFF),
    background = LightPalette.canvas,
    onBackground = LightPalette.ink,
    surface = LightPalette.surface,
    onSurface = LightPalette.ink,
    surfaceVariant = LightPalette.surfaceSubtle,
    onSurfaceVariant = LightPalette.inkSecondary,
    surfaceContainerLowest = LightPalette.surface,
    surfaceContainerLow = Color(0xFFF8F6F2),
    surfaceContainer = LightPalette.canvas,
    surfaceContainerHigh = LightPalette.surfaceSubtle,
    surfaceContainerHighest = Color(0xFFE2DED5),
    surfaceTint = Color.Transparent,
    outline = Color(0xFF7A7E75),
    outlineVariant = LightPalette.border,
    error = LightPalette.statusError,
    onError = LightPalette.onStatusError,
    errorContainer = Color(0xFFFBEAE9),
    onErrorContainer = Color(0xFF751A1C),
)

private val DarkColorScheme: ColorScheme = darkColorScheme(
    primary = DarkPalette.accent,
    onPrimary = DarkPalette.onAccent,
    primaryContainer = DarkPalette.accentSoft,
    onPrimaryContainer = Color(0xFFBCD8FF),
    secondary = Color(0xFFADAEA5),
    onSecondary = Color(0xFF121311),
    secondaryContainer = DarkPalette.surfaceSubtle,
    onSecondaryContainer = DarkPalette.ink,
    tertiary = DarkPalette.statusWarning,
    onTertiary = Color(0xFF291700),
    background = DarkPalette.canvas,
    onBackground = DarkPalette.ink,
    surface = DarkPalette.surface,
    onSurface = DarkPalette.ink,
    surfaceVariant = DarkPalette.surfaceSubtle,
    onSurfaceVariant = DarkPalette.inkSecondary,
    surfaceContainerLowest = Color(0xFF0C0D0B),
    surfaceContainerLow = DarkPalette.canvas,
    surfaceContainer = DarkPalette.surface,
    surfaceContainerHigh = DarkPalette.surfaceSubtle,
    surfaceContainerHighest = Color(0xFF2C2E28),
    surfaceTint = Color.Transparent,
    outline = Color(0xFF6E7168),
    outlineVariant = DarkPalette.border,
    error = DarkPalette.statusError,
    onError = DarkPalette.onStatusError,
    errorContainer = Color(0xFF361918),
    onErrorContainer = Color(0xFFFBCBC9),
)

private val TagTrailTypography = Typography(
    displaySmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 30.sp,
        lineHeight = 36.sp,
        letterSpacing = (-0.6).sp,
    ),
    headlineMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 24.sp,
        lineHeight = 30.sp,
        letterSpacing = (-0.4).sp,
    ),
    headlineSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 20.sp,
        lineHeight = 26.sp,
        letterSpacing = (-0.2).sp,
    ),
    titleLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 18.sp,
        lineHeight = 24.sp,
        letterSpacing = (-0.1).sp,
    ),
    titleMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 16.sp,
        lineHeight = 22.sp,
    ),
    titleSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 14.sp,
        lineHeight = 20.sp,
    ),
    bodyLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 15.sp,
        lineHeight = 22.sp,
    ),
    bodyMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp,
    ),
    bodySmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 12.sp,
        lineHeight = 16.sp,
    ),
    labelLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 14.sp,
        lineHeight = 20.sp,
    ),
    labelMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        letterSpacing = 0.2.sp,
    ),
    labelSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        letterSpacing = 0.1.sp,
    ),
)

private val TagTrailShapes = Shapes(
    extraSmall = RoundedCornerShape(6.dp),
    small = RoundedCornerShape(8.dp),
    medium = RoundedCornerShape(12.dp),
    large = RoundedCornerShape(14.dp),
    extraLarge = RoundedCornerShape(20.dp),
)

private val LocalTagTrailPalette = staticCompositionLocalOf { LightPalette }
private val LocalReducedMotion = staticCompositionLocalOf { false }

object TagTrailThemeTokens {
    val palette: TagTrailPalette
        @Composable
        @ReadOnlyComposable
        get() = LocalTagTrailPalette.current

    val reducedMotion: Boolean
        @Composable
        @ReadOnlyComposable
        get() = LocalReducedMotion.current
}

/**
 * Tracks Android's system "Remove animations" preference dynamically.
 */
@Composable
fun rememberReducedMotion(): Boolean {
    val context = LocalContext.current
    val contentResolver = context.contentResolver

    fun readReduced(): Boolean {
        val scale = try {
            Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
        } catch (_: Throwable) {
            1f
        }
        return scale == 0f || !ValueAnimator.areAnimatorsEnabled()
    }

    var reduced by remember { mutableStateOf(readReduced()) }

    DisposableEffect(contentResolver) {
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                reduced = readReduced()
            }
        }
        val uri = Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE)
        contentResolver.registerContentObserver(uri, false, observer)
        onDispose {
            contentResolver.unregisterContentObserver(observer)
        }
    }

    return reduced
}

@Composable
fun TagTrailTheme(
    darkTheme: Boolean,
    content: @Composable () -> Unit,
) {
    val palette = if (darkTheme) DarkPalette else LightPalette
    val colorScheme = if (darkTheme) DarkColorScheme else LightColorScheme
    val reducedMotion = rememberReducedMotion()

    CompositionLocalProvider(
        LocalTagTrailPalette provides palette,
        LocalReducedMotion provides reducedMotion,
    ) {
        MaterialTheme(
            colorScheme = colorScheme,
            typography = TagTrailTypography,
            shapes = TagTrailShapes,
            content = content,
        )
    }
}
