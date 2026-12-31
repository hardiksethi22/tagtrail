package com.tagtrail.findhub

import okhttp3.ConnectionSpec
import okhttp3.FormBody
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.TlsVersion
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.Socket
import java.net.SocketAddress
import java.net.SocketTimeoutException
import java.security.KeyStore
import java.util.concurrent.TimeUnit
import javax.net.ssl.HandshakeCompletedListener
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLParameters
import javax.net.ssl.SSLSession
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

data class ExchangeTokenResult(
    val aasToken: String,
    val email: String?,
)

/**
 * Pure-Kotlin GpsOAuth client matching `vendor/GoogleFindMyTools` (`gpsoauth`).
 *
 * Uses a custom [SSLSocketFactory] that disables ALPN negotiation while keeping
 * SNI and TLS session tickets enabled so Google's auth endpoint does not reject
 * requests with HTTP 403 Bad Authentication.
 */
class GpsOAuthClient(
    private val authUrl: String = AUTH_URL,
    private val httpClient: OkHttpClient = defaultAuthHttpClient(),
) {
    fun exchangeToken(
        username: String,
        oauthToken: String,
        androidId: String,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): ExchangeTokenResult {
        if (oauthToken.isBlank() || androidId.isBlank()) {
            throw FindHubFailure(FindHubFailureCode.AUTHENTICATION_REQUIRED, message = "Missing OAuth token or Android ID")
        }
        val body = FormBody.Builder()
            .add("accountType", "HOSTED_OR_GOOGLE")
            .apply {
                if (username.isNotBlank()) {
                    add("Email", username)
                }
            }
            .add("has_permission", "1")
            .add("add_account", "1")
            .add("ACCESS_TOKEN", "1")
            .add("Token", oauthToken)
            .add("service", "ac2dm")
            .add("source", "android")
            .add("androidId", androidId)
            .add("device_country", "us")
            .add("operatorCountry", "us")
            .add("lang", "en")
            .add("sdk_version", "17")
            .add("google_play_services_version", "240913000")
            .add("client_sig", CLIENT_SIG)
            .add("callerSig", CLIENT_SIG)
            .add("droidguard_results", "dummy123")
            .build()

        val parsed = executeFormRequest(body, timeoutMs, stageLabel = "gpsoauth-exchange")
        val aasToken = parsed["Token"]
        if (aasToken.isNullOrBlank()) {
            throwGpsOAuthError(parsed, stageLabel = "gpsoauth-exchange")
        }
        val email = parsed["Email"]?.takeIf { it.isNotBlank() }
        return ExchangeTokenResult(aasToken = aasToken, email = email)
    }

    fun performOAuth(
        username: String,
        aasToken: String,
        androidId: String,
        scope: String,
        app: String,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): String {
        if (username.isBlank() || aasToken.isBlank() || androidId.isBlank()) {
            throw FindHubFailure(FindHubFailureCode.AUTHENTICATION_REQUIRED, message = "Missing account credentials")
        }
        val body = FormBody.Builder()
            .add("accountType", "HOSTED_OR_GOOGLE")
            .add("Email", username)
            .add("has_permission", "1")
            .add("EncryptedPasswd", aasToken)
            .add("service", "oauth2:https://www.googleapis.com/auth/$scope")
            .add("source", "android")
            .add("androidId", androidId)
            .add("app", app)
            .add("client_sig", CLIENT_SIG)
            .add("device_country", "us")
            .add("operatorCountry", "us")
            .add("lang", "en")
            .add("sdk_version", "17")
            .add("google_play_services_version", "240913000")
            .build()

        val stageLabel = when (scope) {
            NOVA_SCOPE -> "nova-oauth"
            SPOT_SCOPE -> "spot-oauth"
            else -> "gpsoauth"
        }
        val parsed = executeFormRequest(body, timeoutMs, stageLabel = stageLabel)
        val token = parsed["Auth"]
        if (token.isNullOrBlank()) {
            throwGpsOAuthError(parsed, stageLabel = stageLabel)
        }
        return token
    }

    fun performNovaOAuth(
        username: String,
        aasToken: String,
        androidId: String,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): String = performOAuth(
        username = username,
        aasToken = aasToken,
        androidId = androidId,
        scope = NOVA_SCOPE,
        app = NOVA_APP,
        timeoutMs = timeoutMs,
    )

    fun performSpotOAuth(
        username: String,
        aasToken: String,
        androidId: String,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): String = performOAuth(
        username = username,
        aasToken = aasToken,
        androidId = androidId,
        scope = SPOT_SCOPE,
        app = SPOT_APP,
        timeoutMs = timeoutMs,
    )

    private fun executeFormRequest(
        body: FormBody,
        timeoutMs: Long,
        stageLabel: String = "gpsoauth",
    ): Map<String, String> {
        val boundedTimeout = timeoutMs.coerceAtLeast(1_000L)
        val client = httpClient.newBuilder()
            .connectTimeout(boundedTimeout, TimeUnit.MILLISECONDS)
            .readTimeout(boundedTimeout, TimeUnit.MILLISECONDS)
            .writeTimeout(boundedTimeout, TimeUnit.MILLISECONDS)
            .callTimeout(boundedTimeout, TimeUnit.MILLISECONDS)
            .build()

        val request = Request.Builder()
            .url(authUrl)
            .header("Accept-Encoding", "identity")
            .header("Content-Type", "application/x-www-form-urlencoded")
            .header("User-Agent", USER_AGENT)
            .post(body)
            .build()

        return try {
            client.newCall(request).execute().use { response ->
                // GoogleAuth returns Error=... (e.g. BadAuthentication, NeedsBrowser) with HTTP 403.
                if (response.code == 401 || response.code == 403) {
                    val parsedErr = runCatching {
                        parseAuthResponse(readBodyBounded(response, MAX_RESPONSE_BYTES).toString(Charsets.UTF_8))
                    }.getOrDefault(emptyMap())
                    if (parsedErr.containsKey("Error")) {
                        throwGpsOAuthError(parsedErr, stageLabel = stageLabel, httpStatus = response.code)
                    }
                }
                checkHttpResponse(response, stageLabel = stageLabel)
                val raw = readBodyBounded(response, MAX_RESPONSE_BYTES)
                parseAuthResponse(raw.toString(Charsets.UTF_8))
            }
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: SocketTimeoutException) {
            throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "$stageLabel timed out", cause = e)
        } catch (e: IOException) {
            throw FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "$stageLabel failed", cause = e)
        }
    }

    companion object {
        const val AUTH_URL = "https://android.clients.google.com/auth"
        const val USER_AGENT = "GoogleAuth/1.4"
        const val CLIENT_SIG = "38918a453d07199354f8b19af05ec6562ced5788"
        const val NOVA_SCOPE = "android_device_manager"
        const val NOVA_APP = "com.google.android.apps.adm"
        const val SPOT_SCOPE = "spot"
        const val SPOT_APP = "com.google.android.gms"
        const val MAX_RESPONSE_BYTES = 4 * 1024 * 1024
        const val DEFAULT_TIMEOUT_MS = 15_000L

        fun parseAuthResponse(text: String): Map<String, String> {
            val result = LinkedHashMap<String, String>()
            for (line in text.lineSequence()) {
                val trimmed = line.trim()
                if (trimmed.isEmpty()) continue
                val eq = trimmed.indexOf('=')
                if (eq <= 0) continue
                val key = trimmed.substring(0, eq).trim()
                val value = trimmed.substring(eq + 1)
                if (key.isNotEmpty()) {
                    result[key] = value
                }
            }
            return result
        }

        fun checkHttpResponse(response: Response, stageLabel: String? = null) {
            val prefix = stageLabel?.takeIf { it.isNotBlank() }?.let { "$it: " }.orEmpty()
            when (response.code) {
                200 -> return
                429 -> {
                    val retryHeader = response.header("Retry-After")?.trim()
                    val delayMs = retryHeader
                        ?.toLongOrNull()
                        ?.takeIf { it >= 0L }
                        ?.coerceAtMost(86_400L)
                        ?.times(1_000L)
                    throw FindHubFailure(
                        FindHubFailureCode.RATE_LIMITED,
                        retryAfterMs = delayMs,
                        message = "${prefix}HTTP 429",
                    )
                }
                401, 403 -> throw FindHubFailure(
                    FindHubFailureCode.AUTHENTICATION_REQUIRED,
                    message = "${prefix}HTTP ${response.code}",
                )
                in 500..599 -> throw FindHubFailure(
                    FindHubFailureCode.NETWORK_UNAVAILABLE,
                    message = "${prefix}HTTP ${response.code}",
                )
                else -> throw FindHubFailure(
                    FindHubFailureCode.PROTOCOL_ERROR,
                    message = "${prefix}HTTP ${response.code}",
                )
            }
        }

        fun readBodyBounded(response: Response, maxBytes: Int = MAX_RESPONSE_BYTES): ByteArray {
            val contentLength = response.body?.contentLength() ?: -1L
            if (contentLength > maxBytes.toLong()) {
                throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Response exceeds size limit")
            }
            val stream = response.body?.byteStream() ?: return ByteArray(0)
            val buffer = ByteArray(8192)
            val output = ByteArrayOutputStream()
            var total = 0
            while (true) {
                val read = stream.read(buffer)
                if (read == -1) break
                total += read
                if (total > maxBytes) {
                    throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Response exceeds size limit")
                }
                output.write(buffer, 0, read)
            }
            return output.toByteArray()
        }

        private val SAFE_ERROR_TOKEN = Regex("^[A-Za-z0-9_.-]{1,48}$")

        private fun sanitizeAuthErrorCode(raw: String?): String? {
            val trimmed = raw?.trim().orEmpty()
            return if (SAFE_ERROR_TOKEN.matches(trimmed)) trimmed else null
        }

        private fun throwGpsOAuthError(
            parsed: Map<String, String>,
            stageLabel: String = "gpsoauth",
            httpStatus: Int? = null,
        ): Nothing {
            val rawCode = sanitizeAuthErrorCode(parsed["Error"])
            val error = rawCode.orEmpty().lowercase()
            val message = buildList {
                add(stageLabel)
                if (httpStatus != null) add("HTTP $httpStatus")
                if (rawCode != null) add(rawCode)
            }.joinToString(": ")
            if (
                "ratelimit" in error ||
                "rate_limit" in error ||
                "quota" in error ||
                "too_many" in error ||
                "toomany" in error ||
                "limitexceeded" in error
            ) {
                throw FindHubFailure(FindHubFailureCode.RATE_LIMITED, message = message)
            }
            if (error in setOf("serviceunavailable", "servererror", "internalerror", "networkerror", "temporarily_unavailable")) {
                throw FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = message)
            }
            throw FindHubFailure(FindHubFailureCode.AUTHENTICATION_REQUIRED, message = message)
        }

        fun defaultAuthHttpClient(): OkHttpClient {
            val trustManagerFactory = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
            trustManagerFactory.init(null as KeyStore?)
            val trustManager = trustManagerFactory.trustManagers.filterIsInstance<X509TrustManager>().first()
            val sslContext = SSLContext.getInstance("TLS")
            sslContext.init(null, arrayOf(trustManager), null)

            val spec = ConnectionSpec.Builder(ConnectionSpec.MODERN_TLS)
                .tlsVersions(TlsVersion.TLS_1_3, TlsVersion.TLS_1_2)
                .build()

            return OkHttpClient.Builder()
                .protocols(listOf(Protocol.HTTP_1_1))
                .connectionSpecs(listOf(spec))
                .sslSocketFactory(NoAlpnSessionTicketsSocketFactory(sslContext.socketFactory), trustManager)
                .build()
        }
    }

    /**
     * Wraps platform [SSLSocket] instances so ALPN is always disabled (empty list) while
     * SNI and TLS session tickets remain enabled (required by GoogleAuth/1.4).
     */
    private class NoAlpnSessionTicketsSocketFactory(
        private val delegate: SSLSocketFactory,
    ) : SSLSocketFactory() {
        override fun getDefaultCipherSuites(): Array<String> = delegate.defaultCipherSuites
        override fun getSupportedCipherSuites(): Array<String> = delegate.supportedCipherSuites

        override fun createSocket(): Socket = wrap(delegate.createSocket(), null)

        override fun createSocket(s: Socket, host: String, port: Int, autoClose: Boolean): Socket =
            wrap(delegate.createSocket(s, host, port, autoClose), host)

        override fun createSocket(host: String, port: Int): Socket =
            wrap(delegate.createSocket(host, port), host)

        override fun createSocket(host: String, port: Int, localHost: InetAddress, localPort: Int): Socket =
            wrap(delegate.createSocket(host, port, localHost, localPort), host)

        override fun createSocket(host: InetAddress, port: Int): Socket =
            wrap(delegate.createSocket(host, port), null)

        override fun createSocket(address: InetAddress, port: Int, localAddress: InetAddress, localPort: Int): Socket =
            wrap(delegate.createSocket(address, port, localAddress, localPort), null)

        private fun wrap(socket: Socket, host: String?): Socket {
            if (socket !is SSLSocket) return socket
            val supported = socket.supportedProtocols.toSet()
            val desired = listOf("TLSv1.3", "TLSv1.2").filter { it in supported }.toTypedArray()
            if (desired.isNotEmpty()) {
                socket.enabledProtocols = desired
            }
            enableSessionTickets(socket)
            clearAlpn(socket, host)
            return NoAlpnSSLSocket(socket, host)
        }
    }

    private class NoAlpnSSLSocket(
        private val delegate: SSLSocket,
        private val host: String?,
    ) : SSLSocket() {
        override fun getSupportedCipherSuites(): Array<String> = delegate.supportedCipherSuites
        override fun getEnabledCipherSuites(): Array<String> = delegate.enabledCipherSuites
        override fun setEnabledCipherSuites(suites: Array<out String>?) {
            delegate.enabledCipherSuites = suites
        }

        override fun getSupportedProtocols(): Array<String> = delegate.supportedProtocols
        override fun getEnabledProtocols(): Array<String> = delegate.enabledProtocols
        override fun setEnabledProtocols(protocols: Array<out String>?) {
            delegate.enabledProtocols = protocols
        }

        override fun getSession(): SSLSession = delegate.session
        override fun getHandshakeSession(): SSLSession? = delegate.handshakeSession
        override fun addHandshakeCompletedListener(listener: HandshakeCompletedListener?) {
            delegate.addHandshakeCompletedListener(listener)
        }

        override fun removeHandshakeCompletedListener(listener: HandshakeCompletedListener?) {
            delegate.removeHandshakeCompletedListener(listener)
        }

        override fun startHandshake() {
            enableSessionTickets(delegate)
            clearAlpn(delegate, host)
            delegate.startHandshake()
        }

        override fun setUseClientMode(mode: Boolean) {
            delegate.useClientMode = mode
        }

        override fun getUseClientMode(): Boolean = delegate.useClientMode
        override fun setNeedClientAuth(need: Boolean) {
            delegate.needClientAuth = need
        }

        override fun getNeedClientAuth(): Boolean = delegate.needClientAuth
        override fun setWantClientAuth(want: Boolean) {
            delegate.wantClientAuth = want
        }

        override fun getWantClientAuth(): Boolean = delegate.wantClientAuth
        override fun setEnableSessionCreation(flag: Boolean) {
            delegate.enableSessionCreation = flag
        }

        override fun getEnableSessionCreation(): Boolean = delegate.enableSessionCreation

        override fun getSSLParameters(): SSLParameters = delegate.sslParameters

        override fun setSSLParameters(params: SSLParameters) {
            stripAlpn(params)
            if (!host.isNullOrBlank() && params.serverNames.isNullOrEmpty()) {
                runCatching { params.serverNames = listOf(SNIHostName(host)) }
            }
            delegate.sslParameters = params
        }

        override fun getApplicationProtocol(): String = ""
        override fun getHandshakeApplicationProtocol(): String = ""

        override fun getInputStream(): InputStream = delegate.inputStream
        override fun getOutputStream(): OutputStream = delegate.outputStream
        override fun connect(endpoint: SocketAddress?) = delegate.connect(endpoint)
        override fun connect(endpoint: SocketAddress?, timeout: Int) = delegate.connect(endpoint, timeout)
        override fun bind(bindpoint: SocketAddress?) = delegate.bind(bindpoint)
        override fun getInetAddress(): InetAddress? = delegate.inetAddress
        override fun getLocalAddress(): InetAddress = delegate.localAddress
        override fun getPort(): Int = delegate.port
        override fun getLocalPort(): Int = delegate.localPort
        override fun getRemoteSocketAddress(): SocketAddress? = delegate.remoteSocketAddress
        override fun getLocalSocketAddress(): SocketAddress? = delegate.localSocketAddress
        override fun setSoTimeout(timeout: Int) {
            delegate.soTimeout = timeout
        }

        override fun getSoTimeout(): Int = delegate.soTimeout
        override fun setTcpNoDelay(on: Boolean) {
            delegate.tcpNoDelay = on
        }

        override fun getTcpNoDelay(): Boolean = delegate.tcpNoDelay
        override fun setKeepAlive(on: Boolean) {
            delegate.keepAlive = on
        }

        override fun getKeepAlive(): Boolean = delegate.keepAlive
        override fun close() = delegate.close()
        override fun isClosed(): Boolean = delegate.isClosed
        override fun isConnected(): Boolean = delegate.isConnected
        override fun isBound(): Boolean = delegate.isBound
        override fun isInputShutdown(): Boolean = delegate.isInputShutdown
        override fun isOutputShutdown(): Boolean = delegate.isOutputShutdown
        override fun shutdownInput() = delegate.shutdownInput()
        override fun shutdownOutput() = delegate.shutdownOutput()
    }
}

private fun enableSessionTickets(socket: SSLSocket) {
    runCatching {
        socket.javaClass.getMethod("setUseSessionTickets", Boolean::class.javaPrimitiveType)
            .invoke(socket, true)
    }
}

private fun clearAlpn(socket: SSLSocket, host: String?) {
    val params = socket.sslParameters
    stripAlpn(params)
    if (!host.isNullOrBlank() && params.serverNames.isNullOrEmpty()) {
        runCatching { params.serverNames = listOf(SNIHostName(host)) }
    }
    runCatching { socket.sslParameters = params }
    // Older Android Conscrypt (API 26-28) may also expose setAlpnProtocols(byte[]).
    runCatching {
        socket.javaClass.getMethod("setAlpnProtocols", ByteArray::class.java)
            .invoke(socket, null as Any?)
    }
}

private fun stripAlpn(params: SSLParameters) {
    runCatching {
        params.javaClass.getMethod("setApplicationProtocols", Array<String>::class.java)
            .invoke(params, emptyArray<String>())
    }
}
