package com.tagtrail.ui.auth

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.net.Uri
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import com.tagtrail.core.WebAuthPayload
import com.tagtrail.ui.components.InlineNoticeBanner
import com.tagtrail.ui.theme.TagTrailThemeTokens
import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONObject

private const val EMBEDDED_SETUP_URL = "https://accounts.google.com/EmbeddedSetup"
private const val ACCOUNTS_HOST = "accounts.google.com"
private const val MYACCOUNT_HOST = "myaccount.google.com"
private const val WEB_MESSAGE_OBJECT_NAME = "tagtrailAuthChannel"
private const val JS_INTERFACE_NAME = "tagtrailAuth"
private val ALLOWED_AUTH_ORIGIN_RULES = setOf(
    "https://$ACCOUNTS_HOST",
    "https://*.$ACCOUNTS_HOST",
    "https://$MYACCOUNT_HOST",
    "https://*.$MYACCOUNT_HOST",
)
private val OAUTH_COOKIE_URLS = listOf(
    "https://accounts.google.com",
    "https://accounts.google.com/EmbeddedSetup",
    "https://accounts.google.com/o/android/auth",
    "https://google.com",
    "https://$MYACCOUNT_HOST",
)

private const val VAULT_BRIDGE_JS = """
(function() {
    if (window !== window.top) return;
    if (window.location.protocol !== "https:") return;
    var host = (window.location.hostname || "").toLowerCase();
    var allowed = host === "accounts.google.com" ||
        host === "myaccount.google.com" ||
        host.endsWith(".accounts.google.com") ||
        host.endsWith(".myaccount.google.com");
    if (!allowed) return;
    if (window.__tagtrailBridgeInstalled) return;
    window.__tagtrailBridgeInstalled = true;
    function serializeVaultKeys(value) {
        if (value === null || value === undefined) return "";
        if (typeof value === "string") return value;
        if (Array.isArray(value) || typeof value === "object") {
            try { return JSON.stringify(value); } catch (e) { return ""; }
        }
        return String(value);
    }
    function send(type, vaultKeys) {
        try {
            if (window !== window.top || window.location.protocol !== "https:") return;
            var curHost = (window.location.hostname || "").toLowerCase();
            var curAllowed = curHost === "accounts.google.com" ||
                curHost === "myaccount.google.com" ||
                curHost.endsWith(".accounts.google.com") ||
                curHost.endsWith(".myaccount.google.com");
            if (!curAllowed) return;
            var serialized = serializeVaultKeys(vaultKeys);
            var payload = JSON.stringify({ type: type, vaultKeys: serialized });
            if (window.tagtrailAuthChannel && typeof window.tagtrailAuthChannel.postMessage === "function") {
                window.tagtrailAuthChannel.postMessage(payload);
            } else if (window.tagtrailAuth && typeof window.tagtrailAuth.postEvent === "function") {
                window.tagtrailAuth.postEvent(type, serialized);
            }
        } catch (e) {}
    }
    window.mm = window.mm || {};
    window.mm.setVaultSharedKeys = function(str, vaultKeys) {
        var raw = (vaultKeys !== undefined && vaultKeys !== null) ? vaultKeys : str;
        send("vaultKeys", raw);
    };
    window.mm.closeView = function() {
        send("closeView", "");
    };
})();
"""

private const val EXTRACT_EMAIL_JS = """
(function() {
    var emailPattern = /[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/;
    var selectors = [
        '[data-email]',
        '[data-identifier]',
        'input[type="email"]',
        'input[name="identifier"]',
        'input[name="Email"]',
        '[aria-label*="@"]'
    ];
    for (var i = 0; i < selectors.length; i++) {
        var nodes = document.querySelectorAll(selectors[i]);
        for (var j = 0; j < nodes.length; j++) {
            var el = nodes[j];
            var candidates = [
                el.getAttribute('data-email'),
                el.getAttribute('data-identifier'),
                el.value,
                el.getAttribute('aria-label')
            ];
            for (var k = 0; k < candidates.length; k++) {
                var val = candidates[k];
                if (typeof val === 'string') {
                    var match = val.match(emailPattern);
                    if (match && match[0]) return match[0];
                }
            }
        }
    }
    return null;
})();
"""

private enum class AuthStep(val index: Int) {
    PREPARING(0),
    SIGNING_IN(1),
    UNLOCKING_KEYS(2),
    COMPLETING(3),
}

internal object GoogleAuthNavigation {
    private val REGIONAL_GOOGLE_HOST_REGEX =
        Regex("""^(?:(?:accounts|myaccount|www)\.)?google\.(?:[a-z]{2}|co\.[a-z]{2}|com\.[a-z]{2})$""")
    private val REGIONAL_MYACCOUNT_HOST_REGEX =
        Regex("""^myaccount\.google\.(?:[a-z]{2}|co\.[a-z]{2}|com\.[a-z]{2})$""")

    fun isTrustedBridgeHost(host: String?): Boolean {
        if (host.isNullOrBlank()) return false
        val normalized = host.lowercase()
        return normalized == ACCOUNTS_HOST ||
            normalized.endsWith(".$ACCOUNTS_HOST") ||
            normalized == MYACCOUNT_HOST ||
            normalized.endsWith(".$MYACCOUNT_HOST")
    }

    fun isTrustedBridgeOrigin(scheme: String?, host: String?, port: Int): Boolean {
        if (scheme?.lowercase() != "https") return false
        if (port != -1 && port != 443) return false
        return isTrustedBridgeHost(host)
    }

    fun isMyAccountHost(host: String?): Boolean {
        if (host.isNullOrBlank()) return false
        val normalized = host.lowercase()
        return normalized == MYACCOUNT_HOST ||
            normalized.endsWith(".$MYACCOUNT_HOST") ||
            REGIONAL_MYACCOUNT_HOST_REGEX.matches(normalized)
    }

    fun isAllowedGoogleAuthHost(host: String?): Boolean {
        if (host.isNullOrBlank()) return false
        val normalized = host.lowercase()
        return normalized == "google.com" ||
            normalized.endsWith(".google.com") ||
            normalized == "accounts.youtube.com" ||
            normalized == "consent.youtube.com" ||
            REGIONAL_GOOGLE_HOST_REGEX.matches(normalized)
    }

    fun isAllowedMainFrameParts(scheme: String?, host: String?, port: Int, userInfo: String? = null): Boolean {
        if (scheme?.lowercase() != "https") return false
        if (port != -1 && port != 443) return false
        if (!userInfo.isNullOrEmpty()) return false
        return isAllowedGoogleAuthHost(host)
    }

    fun extractOAuthTokenFromCookieHeader(rawCookies: String?): String? {
        if (rawCookies.isNullOrBlank()) return null
        for (entry in rawCookies.split(";")) {
            val trimmed = entry.trim()
            if (!trimmed.startsWith("oauth_token=")) continue
            val value = trimmed
                .substringAfter("oauth_token=")
                .trim()
                .removeSurrounding("\"")
                .trim()
            if (value.isNotEmpty()) return value
        }
        return null
    }
}

private fun isMyAccountHost(host: String?): Boolean =
    GoogleAuthNavigation.isMyAccountHost(host)

private fun isTrustedBridgeHost(host: String?): Boolean =
    GoogleAuthNavigation.isTrustedBridgeHost(host)

private fun isAllowedAuthOrigin(origin: Uri?): Boolean {
    if (origin == null) return false
    return GoogleAuthNavigation.isTrustedBridgeOrigin(origin.scheme, origin.host, origin.port)
}

private fun isAllowedMainFrameUri(uri: Uri?): Boolean {
    if (uri == null) return false
    return GoogleAuthNavigation.isAllowedMainFrameParts(uri.scheme, uri.host, uri.port, uri.userInfo)
}

private fun extractOAuthTokenFromCookies(
    cookieManager: CookieManager,
    urls: List<String>,
): String? {
    for (url in urls) {
        val token = GoogleAuthNavigation.extractOAuthTokenFromCookieHeader(cookieManager.getCookie(url))
        if (!token.isNullOrBlank()) return token
    }
    return null
}

private fun extractOAuthTokenFromUrl(uri: Uri?): String? {
    if (!isAllowedMainFrameUri(uri)) return null
    return runCatching {
        uri?.getQueryParameter("oauth_token")?.trim()?.takeIf { it.isNotBlank() }
    }.getOrNull()
}

private fun parseEvaluateJsString(raw: String?): String? {
    if (raw.isNullOrBlank() || raw == "null") return null
    return runCatching {
        JSONObject("{\"v\":$raw}").optString("v").takeIf { it.isNotBlank() }
    }.getOrNull()
}

private fun clearWebViewSession(webView: WebView?) {
    runCatching {
        CookieManager.getInstance().removeAllCookies(null)
        CookieManager.getInstance().flush()
    }
    runCatching {
        webView?.clearCache(true)
        webView?.clearFormData()
        webView?.clearHistory()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GoogleSignInScreen(
    fetchUnlockUrl: suspend () -> Result<String>,
    onComplete: (WebAuthPayload) -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = TagTrailThemeTokens.palette
    val reducedMotion = TagTrailThemeTokens.reducedMotion
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current

    var retryToken by remember { mutableStateOf(0) }
    var unlockUrl by remember { mutableStateOf<String?>(null) }
    var step by remember { mutableStateOf(AuthStep.PREPARING) }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var isWebLoading by remember { mutableStateOf(true) }
    var oauthTokenCaptured by remember { mutableStateOf(false) }
    var didStartUnlock by remember { mutableStateOf(false) }
    var showPasskeyNotice by remember { mutableStateOf(true) }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }

    val authState = remember {
        object {
            var oauthToken: String? = null
            var email: String? = null
            var completed: Boolean = false
            var startedUnlock: Boolean = false
            var lastHost: String? = null
            val disposed = AtomicBoolean(false)
            val mainHandler = Handler(Looper.getMainLooper())
        }
    }

    LaunchedEffect(retryToken) {
        errorMessage = null
        unlockUrl = null
        step = AuthStep.PREPARING
        oauthTokenCaptured = false
        didStartUnlock = false
        authState.oauthToken = null
        authState.email = null
        authState.completed = false
        authState.startedUnlock = false

        val result = fetchUnlockUrl()
        result
            .onSuccess { url ->
                if (url.isBlank()) {
                    errorMessage = "Missing Google key-unlock URL. Please try again."
                } else {
                    unlockUrl = url
                    step = AuthStep.SIGNING_IN
                }
            }
            .onFailure { err ->
                errorMessage = err.message ?: "Could not prepare Google sign-in. Check your connection and try again."
            }
    }

    fun navigateToUnlock(targetUrl: String) {
        val view = webViewRef ?: return
        if (authState.startedUnlock || authState.completed) return
        authState.startedUnlock = true
        didStartUnlock = true
        step = AuthStep.UNLOCKING_KEYS
        view.loadUrl(targetUrl)
    }

    BackHandler {
        val view = webViewRef
        if (view != null && view.canGoBack() && step == AuthStep.SIGNING_IN) {
            view.goBack()
        } else {
            onClose()
        }
    }

    DisposableEffect(lifecycleOwner, webViewRef) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> webViewRef?.onResume()
                Lifecycle.Event.ON_PAUSE -> webViewRef?.onPause()
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            authState.disposed.set(true)
            val view = webViewRef
            authState.mainHandler.removeCallbacksAndMessages(null)
            authState.oauthToken = null
            runCatching {
                view?.stopLoading()
                if (view != null && WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
                    WebViewCompat.removeWebMessageListener(view, WEB_MESSAGE_OBJECT_NAME)
                }
                view?.removeJavascriptInterface(JS_INTERFACE_NAME)
                clearWebViewSession(view)
                view?.destroy()
            }
            webViewRef = null
        }
    }

    Scaffold(
        modifier = modifier
            .fillMaxSize()
            .windowInsetsPadding(WindowInsets.safeDrawing),
        containerColor = palette.canvas,
        topBar = {
            Column(modifier = Modifier.background(palette.surface)) {
                TopAppBar(
                    colors = TopAppBarDefaults.topAppBarColors(
                        containerColor = palette.surface,
                        titleContentColor = palette.ink,
                        navigationIconContentColor = palette.ink,
                        actionIconContentColor = palette.inkSecondary,
                    ),
                    navigationIcon = {
                        IconButton(
                            onClick = onClose,
                            modifier = Modifier.size(48.dp),
                        ) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                                contentDescription = "Close sign-in",
                            )
                        }
                    },
                    title = {
                        Column {
                            Text(
                                text = "Sign in with Google",
                                style = MaterialTheme.typography.titleMedium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = "Encrypted locally with Android Keystore",
                                style = MaterialTheme.typography.labelSmall,
                                color = palette.inkMuted,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    },
                    actions = {
                        if (step == AuthStep.SIGNING_IN || step == AuthStep.UNLOCKING_KEYS) {
                            IconButton(
                                onClick = { webViewRef?.reload() },
                                modifier = Modifier.size(48.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Refresh,
                                    contentDescription = "Reload page",
                                )
                            }
                        }
                    },
                )

                AuthStepHeader(step = step)

                if (isWebLoading && errorMessage == null && unlockUrl != null) {
                    LinearProgressIndicator(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(2.dp),
                        color = palette.accent,
                        trackColor = palette.accentSoft,
                    )
                } else {
                    HorizontalDivider(color = palette.border)
                }
            }
        },
        bottomBar = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(palette.surface),
            ) {
                HorizontalDivider(thickness = 1.dp, color = palette.border)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    AnimatedVisibility(
                        visible = oauthTokenCaptured && !didStartUnlock && unlockUrl != null && errorMessage == null,
                        enter = fadeIn(tween(if (reducedMotion) 0 else 180)),
                        exit = fadeOut(tween(if (reducedMotion) 0 else 140)),
                    ) {
                        Button(
                            onClick = { unlockUrl?.let(::navigateToUnlock) },
                            shape = RoundedCornerShape(10.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = palette.accent,
                                contentColor = palette.onAccent,
                            ),
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 50.dp),
                        ) {
                            Text("Continue to Key Unlock")
                            Spacer(modifier = Modifier.width(8.dp))
                            Icon(
                                imageVector = Icons.AutoMirrored.Rounded.ArrowForward,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    }

                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Lock,
                            contentDescription = null,
                            tint = palette.inkMuted,
                            modifier = Modifier.size(14.dp),
                        )
                        Text(
                            text = "Private browser session — cookies and cache are cleared when this screen closes.",
                            style = MaterialTheme.typography.labelSmall,
                            color = palette.inkMuted,
                        )
                    }
                }
            }
        },
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .background(palette.canvas),
        ) {
            when {
                errorMessage != null -> {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(52.dp)
                                .clip(CircleShape)
                                .background(MaterialTheme.colorScheme.errorContainer),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.ErrorOutline,
                                contentDescription = null,
                                tint = palette.statusError,
                                modifier = Modifier.size(26.dp),
                            )
                        }
                        Spacer(modifier = Modifier.height(14.dp))
                        Text(
                            text = "Sign-in paused",
                            style = MaterialTheme.typography.titleLarge,
                            color = palette.ink,
                        )
                        Spacer(modifier = Modifier.height(8.dp))
                        Text(
                            text = errorMessage.orEmpty(),
                            style = MaterialTheme.typography.bodyMedium,
                            color = palette.inkSecondary,
                            textAlign = TextAlign.Center,
                        )
                        Spacer(modifier = Modifier.height(20.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Button(
                                onClick = { retryToken += 1 },
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = palette.accent,
                                    contentColor = palette.onAccent,
                                ),
                                modifier = Modifier.heightIn(min = 48.dp),
                            ) {
                                Text("Try Again")
                            }
                            OutlinedButton(
                                onClick = onClose,
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.outlinedButtonColors(
                                    contentColor = palette.ink,
                                ),
                                border = BorderStroke(1.dp, palette.border),
                                modifier = Modifier.heightIn(min = 48.dp),
                            ) {
                                Text("Close")
                            }
                        }
                    }
                }

                unlockUrl == null -> {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(24.dp)
                            .semantics { liveRegion = LiveRegionMode.Polite },
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center,
                    ) {
                        CircularProgressIndicator(
                            color = palette.accent,
                            trackColor = palette.accentSoft,
                        )
                        Spacer(modifier = Modifier.height(16.dp))
                        Text(
                            text = "Preparing secure sign-in…",
                            style = MaterialTheme.typography.titleSmall,
                            color = palette.ink,
                        )
                        Spacer(modifier = Modifier.height(4.dp))
                        Text(
                            text = "Requesting Find Hub key-unlock challenge from Google.",
                            style = MaterialTheme.typography.bodySmall,
                            color = palette.inkSecondary,
                            textAlign = TextAlign.Center,
                        )
                    }
                }

                else -> {
                    val activeUnlockUrl = unlockUrl.orEmpty()
                    Column(modifier = Modifier.fillMaxSize()) {
                        AnimatedVisibility(
                            visible = showPasskeyNotice,
                            enter = fadeIn(tween(if (reducedMotion) 0 else 180)),
                            exit = fadeOut(tween(if (reducedMotion) 0 else 140)),
                        ) {
                            InlineNoticeBanner(
                                message = "Passkeys don't work in embedded WebViews. Use password/2FA here, or import secrets.json from TagTrail for macOS.",
                                isError = false,
                                leadingIcon = Icons.Outlined.Info,
                                onDismiss = { showPasskeyNotice = false },
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                            )
                        }
                        AndroidView(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            factory = {
                            createAuthWebView(
                                context = context,
                                unlockUrl = activeUnlockUrl,
                                isDisposed = { authState.disposed.get() },
                                onHostChanged = { host -> authState.lastHost = host },
                                onLoadingChanged = { loading -> isWebLoading = loading },
                                onOAuthTokenCaptured = { token ->
                                    authState.oauthToken = token
                                    oauthTokenCaptured = true
                                },
                                onEmailCaptured = { email ->
                                    if (authState.email.isNullOrBlank()) {
                                        authState.email = email
                                    }
                                },
                                onAdvanceToUnlock = {
                                    navigateToUnlock(activeUnlockUrl)
                                },
                                onBridgeEvent = { type, vaultKeys, origin ->
                                    authState.mainHandler.post {
                                        if (authState.completed || authState.disposed.get()) return@post
                                        if (origin != null && !isAllowedAuthOrigin(origin)) return@post
                                        val currentUri = runCatching {
                                            Uri.parse(webViewRef?.url.orEmpty())
                                        }.getOrNull()
                                        val currentHost = currentUri?.host ?: authState.lastHost
                                        val trustedBridge = if (origin != null) {
                                            isAllowedAuthOrigin(origin)
                                        } else {
                                            isTrustedBridgeHost(currentHost)
                                        }
                                        if (!trustedBridge) return@post

                                        when (type) {
                                            "vaultKeys" -> {
                                                val token = authState.oauthToken
                                                if (vaultKeys.isBlank()) return@post
                                                if (token.isNullOrBlank()) {
                                                    errorMessage = "Key unlock finished, but Google's OAuth session token was missing. Please try again."
                                                    return@post
                                                }
                                                authState.completed = true
                                                step = AuthStep.COMPLETING
                                                val payload = WebAuthPayload(
                                                    oauthToken = token,
                                                    vaultKeys = vaultKeys,
                                                    username = authState.email.orEmpty(),
                                                )
                                                authState.oauthToken = null
                                                clearWebViewSession(webViewRef)
                                                onComplete(payload)
                                            }
                                            "closeView" -> {
                                                authState.mainHandler.postDelayed({
                                                    if (!authState.completed && !authState.disposed.get()) {
                                                        errorMessage = "Google closed key verification before finishing. Please try again."
                                                    }
                                                }, 500L)
                                            }
                                        }
                                    }
                                },
                                onMainFrameError = { message ->
                                    if (!authState.completed && !authState.disposed.get()) {
                                        isWebLoading = false
                                        errorMessage = message
                                    }
                                },
                            ).also { webViewRef = it }
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun AuthStepHeader(step: AuthStep) {
    val palette = TagTrailThemeTokens.palette
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        StepChip(
            number = "1",
            label = "Google Account",
            active = step == AuthStep.SIGNING_IN,
            done = step.index > AuthStep.SIGNING_IN.index,
            modifier = Modifier.weight(1f, fill = false),
        )
        Box(
            modifier = Modifier
                .width(16.dp)
                .height(1.dp)
                .background(palette.border),
        )
        StepChip(
            number = "2",
            label = "Unlock Keys",
            active = step == AuthStep.UNLOCKING_KEYS,
            done = step.index > AuthStep.UNLOCKING_KEYS.index,
            modifier = Modifier.weight(1f, fill = false),
        )
    }
}

@Composable
private fun StepChip(
    number: String,
    label: String,
    active: Boolean,
    done: Boolean,
    modifier: Modifier = Modifier,
) {
    val palette = TagTrailThemeTokens.palette
    val badgeBg = when {
        done -> palette.statusSuccess
        active -> palette.accent
        else -> palette.surfaceSubtle
    }
    val badgeFg = when {
        done -> palette.surface
        active -> palette.onAccent
        else -> palette.inkMuted
    }
    val textColor = when {
        active || done -> palette.ink
        else -> palette.inkMuted
    }

    Row(
        modifier = modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Box(
            modifier = Modifier
                .size(22.dp)
                .clip(CircleShape)
                .background(badgeBg),
            contentAlignment = Alignment.Center,
        ) {
            if (done) {
                Icon(
                    imageVector = Icons.Rounded.Check,
                    contentDescription = null,
                    tint = badgeFg,
                    modifier = Modifier.size(13.dp),
                )
            } else {
                Text(
                    text = number,
                    style = MaterialTheme.typography.labelSmall.copy(
                        fontWeight = FontWeight.Bold,
                        fontFeatureSettings = "tnum",
                    ),
                    color = badgeFg,
                )
            }
        }
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium.copy(
                fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
            ),
            color = textColor,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

private class TagTrailAuthBridge(
    private val onEvent: (type: String, vaultKeys: String) -> Unit,
) {
    @JavascriptInterface
    fun postEvent(type: String, vaultKeys: String) {
        onEvent(type, vaultKeys)
    }
}

@SuppressLint("SetJavaScriptEnabled")
private fun createAuthWebView(
    context: android.content.Context,
    unlockUrl: String,
    isDisposed: () -> Boolean,
    onHostChanged: (String?) -> Unit,
    onLoadingChanged: (Boolean) -> Unit,
    onOAuthTokenCaptured: (String) -> Unit,
    onEmailCaptured: (String) -> Unit,
    onAdvanceToUnlock: () -> Unit,
    onBridgeEvent: (type: String, vaultKeys: String, origin: Uri?) -> Unit,
    onMainFrameError: (String) -> Unit,
): WebView {
    val cookieManager = CookieManager.getInstance()
    val webView = WebView(context)
    cookieManager.setAcceptCookie(true)
    cookieManager.setAcceptThirdPartyCookies(webView, true)

    with(webView.settings) {
        javaScriptEnabled = true
        domStorageEnabled = true
        allowFileAccess = false
        allowContentAccess = false
        databaseEnabled = false
        mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        setSupportMultipleWindows(false)
        cacheMode = WebSettings.LOAD_NO_CACHE
    }

    val supportsWebMessageListener =
        WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)
    if (supportsWebMessageListener) {
        WebViewCompat.addWebMessageListener(
            webView,
            WEB_MESSAGE_OBJECT_NAME,
            ALLOWED_AUTH_ORIGIN_RULES,
        ) { _, message, sourceOrigin, isMainFrame, _ ->
            if (!isMainFrame || !isAllowedAuthOrigin(sourceOrigin)) return@addWebMessageListener
            val raw = message.data ?: return@addWebMessageListener
            val parsed = runCatching { JSONObject(raw) }.getOrNull() ?: return@addWebMessageListener
            val type = parsed.optString("type").takeIf { it.isNotBlank() } ?: return@addWebMessageListener
            val vaultKeys = when (val rawVaultKeys = parsed.opt("vaultKeys")) {
                null, JSONObject.NULL -> ""
                is String -> rawVaultKeys
                else -> rawVaultKeys.toString()
            }
            onBridgeEvent(type, vaultKeys, sourceOrigin)
        }
    } else {
        // Fallback strictly for older WebViews lacking WEB_MESSAGE_LISTENER.
        // JS enforces window === window.top && location.protocol/hostname, and native verifies main-frame host.
        webView.addJavascriptInterface(
            TagTrailAuthBridge { type, vaultKeys ->
                onBridgeEvent(type, vaultKeys, null)
            },
            JS_INTERFACE_NAME,
        )
    }

    val supportsDocumentStartScript =
        WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
    if (supportsDocumentStartScript) {
        WebViewCompat.addDocumentStartJavaScript(
            webView,
            VAULT_BRIDGE_JS,
            ALLOWED_AUTH_ORIGIN_RULES,
        )
    }

    fun inspectOAuthToken(currentUri: Uri?) {
        val currentUrl = currentUri?.toString()
        val tokenFromUrl = extractOAuthTokenFromUrl(currentUri)
        val urlsToCheck = buildList {
            currentUrl?.takeIf { isAllowedMainFrameUri(currentUri) }?.let(::add)
            addAll(OAUTH_COOKIE_URLS)
        }.distinct()
        val token = tokenFromUrl ?: extractOAuthTokenFromCookies(cookieManager, urlsToCheck)
        if (!token.isNullOrBlank()) {
            onOAuthTokenCaptured(token)
            if (isMyAccountHost(currentUri?.host)) {
                onAdvanceToUnlock()
            }
        }
    }

    webView.webViewClient = object : WebViewClient() {
        override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
            onLoadingChanged(true)
            val uri = runCatching { Uri.parse(url.orEmpty()) }.getOrNull()
            val host = uri?.host
            onHostChanged(host)
            // Safe fallback when DOCUMENT_START_SCRIPT isn't available on older WebView builds
            if (!supportsDocumentStartScript && isTrustedBridgeHost(host)) {
                view?.evaluateJavascript(VAULT_BRIDGE_JS, null)
            }
            inspectOAuthToken(uri)
        }

        override fun onPageFinished(view: WebView?, url: String?) {
            onLoadingChanged(false)
            val uri = runCatching { Uri.parse(url.orEmpty()) }.getOrNull()
            val host = uri?.host
            onHostChanged(host)
            if (isTrustedBridgeHost(host)) {
                if (!supportsDocumentStartScript) {
                    view?.evaluateJavascript(VAULT_BRIDGE_JS, null)
                }
                view?.evaluateJavascript(EXTRACT_EMAIL_JS) { raw ->
                    val cleaned = parseEvaluateJsString(raw)?.takeIf { it.contains("@") }
                    if (!cleaned.isNullOrBlank()) {
                        onEmailCaptured(cleaned)
                    }
                }
            }
            inspectOAuthToken(uri)
        }

        override fun doUpdateVisitedHistory(view: WebView?, url: String?, isReload: Boolean) {
            super.doUpdateVisitedHistory(view, url, isReload)
            val uri = runCatching { Uri.parse(url.orEmpty()) }.getOrNull()
            if (isAllowedMainFrameUri(uri)) {
                onHostChanged(uri?.host)
                inspectOAuthToken(uri)
            }
        }

        override fun shouldOverrideUrlLoading(
            view: WebView?,
            request: WebResourceRequest?,
        ): Boolean {
            if (request?.isForMainFrame != true) return false
            val uri = request.url
            if (!isAllowedMainFrameUri(uri)) {
                // Block non-HTTPS or non-Google auth main-frame navigations
                return true
            }
            val host = uri.host
            onHostChanged(host)
            inspectOAuthToken(uri)
            if (isMyAccountHost(host)) {
                val hasToken = extractOAuthTokenFromUrl(uri) != null ||
                    extractOAuthTokenFromCookies(cookieManager, OAUTH_COOKIE_URLS) != null
                if (hasToken) {
                    onAdvanceToUnlock()
                    return true
                }
            }
            return false
        }

        override fun onReceivedError(
            view: WebView?,
            request: WebResourceRequest?,
            error: WebResourceError?,
        ) {
            if (request?.isForMainFrame != true) return
            val code = error?.errorCode ?: return
            // Ignore aborted/cancelled loads during intentional redirects
            if (code == ERROR_UNKNOWN) return
            val host = request.url?.host?.takeIf { it.isNotBlank() } ?: "Google sign-in page"
            val desc = error.description?.toString()?.takeIf { it.isNotBlank() }
                ?: "error $code"
            onMainFrameError("Could not load $host ($desc).")
        }

        override fun onReceivedSslError(
            view: WebView?,
            handler: SslErrorHandler?,
            error: SslError?,
        ) {
            handler?.cancel()
            val host = runCatching { Uri.parse(error?.url.orEmpty()).host }
                .getOrNull()
                ?.takeIf { it.isNotBlank() }
                ?: "Google sign-in"
            onMainFrameError("Secure connection verification failed for $host.")
        }
    }

    webView.clearCache(true)
    if (unlockUrl.isBlank()) {
        onMainFrameError("Missing Google key-unlock URL.")
        return webView
    }

    // Wait for cookie wipe to finish before initiating EmbeddedSetup so stale sessions cannot leak.
    cookieManager.removeAllCookies {
        runCatching { cookieManager.flush() }
        if (!isDisposed()) {
            webView.post {
                if (!isDisposed()) {
                    webView.loadUrl(EMBEDDED_SETUP_URL)
                }
            }
        }
    }
    return webView
}
