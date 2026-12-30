package com.tagtrail.ui.onboarding

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.Map
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.tagtrail.core.ConnectionState
import com.tagtrail.core.TagTrailUiState
import com.tagtrail.ui.components.InlineNoticeBanner
import com.tagtrail.ui.components.StageProgressBanner
import com.tagtrail.ui.components.TagTrailBrandMark
import com.tagtrail.ui.components.readBoundedUtf8Text
import com.tagtrail.ui.theme.TagTrailThemeTokens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun OnboardingScreen(
    uiState: TagTrailUiState,
    onSignInWithGoogle: () -> Unit,
    onExploreDemo: () -> Unit,
    onImportSecretsJson: (String) -> Unit,
    onImportError: (String) -> Unit,
    onCancelOperation: () -> Unit,
    onDismissStatus: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = TagTrailThemeTokens.palette
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var showPrivacyDialog by remember { mutableStateOf(false) }

    val secretsPicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val readResult = withContext(Dispatchers.IO) {
                runCatching {
                    readBoundedUtf8Text(context.contentResolver, uri)
                }
            }
            readResult
                .onSuccess { content -> onImportSecretsJson(content) }
                .onFailure { err ->
                    onImportError(err.message ?: "Failed to read secrets.json.")
                }
        }
    }

    val isLoading = uiState.connectionState == ConnectionState.LOADING || uiState.isBusy

    Surface(
        modifier = modifier.fillMaxSize(),
        color = palette.canvas,
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeDrawing),
        ) {
            val isWide = maxWidth >= 720.dp
            val scrollState = rememberScrollState()

            if (isWide) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(scrollState)
                        .padding(horizontal = 40.dp, vertical = 32.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Row(
                        modifier = Modifier.widthIn(max = 920.dp),
                        horizontalArrangement = Arrangement.spacedBy(48.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        OnboardingBrandColumn(
                            onShowPrivacy = { showPrivacyDialog = true },
                            modifier = Modifier.weight(1.1f),
                        )
                        VerticalDivider(
                            modifier = Modifier.height(280.dp),
                            color = palette.border,
                        )
                        OnboardingActionColumn(
                            uiState = uiState,
                            isLoading = isLoading,
                            onSignInWithGoogle = onSignInWithGoogle,
                            onExploreDemo = onExploreDemo,
                            onOpenSecretsPicker = {
                                secretsPicker.launch(arrayOf("application/json", "text/plain", "*/*"))
                            },
                            onCancelOperation = onCancelOperation,
                            onDismissStatus = onDismissStatus,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            } else {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(scrollState)
                        .padding(horizontal = 24.dp, vertical = 28.dp),
                    verticalArrangement = Arrangement.spacedBy(28.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Spacer(modifier = Modifier.height(8.dp))
                    OnboardingBrandColumn(
                        onShowPrivacy = { showPrivacyDialog = true },
                        modifier = Modifier.widthIn(max = 460.dp).fillMaxWidth(),
                    )
                    HorizontalDivider(
                        modifier = Modifier.widthIn(max = 460.dp),
                        color = palette.border,
                    )
                    OnboardingActionColumn(
                        uiState = uiState,
                        isLoading = isLoading,
                        onSignInWithGoogle = onSignInWithGoogle,
                        onExploreDemo = onExploreDemo,
                        onOpenSecretsPicker = {
                            secretsPicker.launch(arrayOf("application/json", "text/plain", "*/*"))
                        },
                        onCancelOperation = onCancelOperation,
                        onDismissStatus = onDismissStatus,
                        modifier = Modifier.widthIn(max = 460.dp).fillMaxWidth(),
                    )
                    Spacer(modifier = Modifier.height(8.dp))
                }
            }
        }
    }

    if (showPrivacyDialog) {
        AlertDialog(
            onDismissRequest = { showPrivacyDialog = false },
            containerColor = palette.surface,
            titleContentColor = palette.ink,
            textContentColor = palette.inkSecondary,
            tonalElevation = 0.dp,
            title = { Text("Privacy and scope") },
            text = {
                Text(
                    text = "TagTrail reads sightings from an unofficial Google Find Hub integration — not continuous GPS. " +
                        "Auth tokens are encrypted with Android Keystore, while sighting history lives locally in SQLite on this device. " +
                        "Map tiles are loaded directly from CARTO basemaps. Use only with trackers you are authorized to locate.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = palette.inkSecondary,
                )
            },
            confirmButton = {
                TextButton(
                    onClick = { showPrivacyDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text("Got it")
                }
            },
        )
    }
}

@Composable
private fun OnboardingBrandColumn(
    onShowPrivacy: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = TagTrailThemeTokens.palette
    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            TagTrailBrandMark(size = 52.dp)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = "TagTrail",
                    style = MaterialTheme.typography.headlineMedium,
                    color = palette.ink,
                )
                Text(
                    text = "Find Hub for Android",
                    style = MaterialTheme.typography.labelLarge,
                    color = palette.accent,
                )
            }
        }

        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(
                text = "Your trackers, clearly mapped",
                style = MaterialTheme.typography.displaySmall,
                color = palette.ink,
            )
            Text(
                text = "View Google Find Hub sightings on a calm map with a searchable local history stored on your device using SQLite and Android Keystore.",
                style = MaterialTheme.typography.bodyLarge,
                color = palette.inkSecondary,
            )
        }

        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            GuaranteeItem(
                icon = Icons.Outlined.Lock,
                text = "Credentials stay encrypted in Android Keystore — TagTrail never sees your password.",
            )
            GuaranteeItem(
                icon = Icons.Outlined.Map,
                text = "Live sightings, accuracy readouts, and chronological trails on clean light and dark basemaps.",
            )
            GuaranteeItem(
                icon = Icons.Outlined.Shield,
                text = "Sighting history remains local in SQLite with no TagTrail cloud or analytics.",
            )
        }

        TextButton(
            onClick = onShowPrivacy,
            contentPadding = PaddingValues(horizontal = 4.dp, vertical = 8.dp),
            modifier = Modifier.heightIn(min = 48.dp),
        ) {
            Text(
                text = "Privacy and integration scope",
                style = MaterialTheme.typography.labelLarge,
                color = palette.inkSecondary,
            )
        }
    }
}

@Composable
private fun GuaranteeItem(
    icon: ImageVector,
    text: String,
) {
    val palette = TagTrailThemeTokens.palette
    Row(
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Surface(
            shape = RoundedCornerShape(8.dp),
            color = palette.accentSoft,
            border = BorderStroke(1.dp, palette.accent.copy(alpha = 0.2f)),
            tonalElevation = 0.dp,
        ) {
            Box(
                modifier = Modifier.size(32.dp),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = palette.accent,
                    modifier = Modifier.size(16.dp),
                )
            }
        }
        Text(
            text = text,
            style = MaterialTheme.typography.bodyMedium,
            color = palette.inkSecondary,
            modifier = Modifier.padding(top = 4.dp),
        )
    }
}

@Composable
private fun OnboardingActionColumn(
    uiState: TagTrailUiState,
    isLoading: Boolean,
    onSignInWithGoogle: () -> Unit,
    onExploreDemo: () -> Unit,
    onOpenSecretsPicker: () -> Unit,
    onCancelOperation: () -> Unit,
    onDismissStatus: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = TagTrailThemeTokens.palette

    Surface(
        modifier = modifier,
        shape = MaterialTheme.shapes.large,
        color = palette.surface,
        border = BorderStroke(1.dp, palette.border),
        tonalElevation = 0.dp,
    ) {
        Column(
            modifier = Modifier.padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = "Get started",
                style = MaterialTheme.typography.titleLarge,
                color = palette.ink,
            )
            Text(
                text = "Connect your Google account directly, import credentials from desktop, or preview offline.",
                style = MaterialTheme.typography.bodyMedium,
                color = palette.inkSecondary,
            )

            Spacer(modifier = Modifier.height(4.dp))

            Button(
                onClick = onSignInWithGoogle,
                enabled = !isLoading,
                shape = RoundedCornerShape(10.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = palette.accent,
                    contentColor = palette.onAccent,
                    disabledContainerColor = palette.surfaceSubtle,
                    disabledContentColor = palette.inkMuted,
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 52.dp),
            ) {
                Text("Sign in with Google")
                Spacer(modifier = Modifier.width(8.dp))
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.ArrowForward,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
            }

            FilledTonalButton(
                onClick = onOpenSecretsPicker,
                enabled = !isLoading,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(1.dp, palette.accent.copy(alpha = 0.35f)),
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor = palette.accentSoft,
                    contentColor = palette.accent,
                    disabledContainerColor = palette.surfaceSubtle,
                    disabledContentColor = palette.inkMuted,
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 50.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.UploadFile,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(modifier = Modifier.width(8.dp))
                Text("Import secrets.json")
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
                        text = "For passkey / hardware-key accounts, sign in on desktop and import secrets.json; in-app WebView sign-in supports password/2FA only.",
                        style = MaterialTheme.typography.bodySmall,
                        color = palette.inkSecondary,
                    )
                }
            }

            OutlinedButton(
                onClick = onExploreDemo,
                enabled = !isLoading,
                shape = RoundedCornerShape(10.dp),
                colors = ButtonDefaults.outlinedButtonColors(
                    contentColor = palette.ink,
                ),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp),
                border = BorderStroke(1.dp, palette.border),
            ) {
                Text("Explore Demo")
            }

            StageProgressBanner(
                visible = isLoading,
                message = uiState.pollStageMessage ?: "Connecting to Google Find Hub…",
                onCancel = onCancelOperation,
            )

            uiState.statusNotice?.let { notice ->
                InlineNoticeBanner(
                    message = notice.message,
                    isError = notice.isError,
                    onDismiss = onDismissStatus,
                )
            }
        }
    }
}
