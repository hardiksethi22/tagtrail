package com.tagtrail.findhub

import kotlinx.coroutines.delay
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.net.SocketTimeoutException
import java.security.KeyPairGenerator
import java.security.SecureRandom
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.UUID
import java.util.concurrent.TimeUnit

data class CheckinResult(
    val androidId: String,
    val securityToken: String,
)

/**
 * Pure-Kotlin GCM checkin/register and Firebase Installations / FCM registration client
 * matching `vendor/GoogleFindMyTools/Auth/firebase_messaging/fcmregister.py`.
 */
class FcmRegisterClient(
    private val checkinUrl: String = GCM_CHECKIN_URL,
    private val registerUrl: String = GCM_REGISTER_URL,
    private val installationsBaseUrl: String = FCM_INSTALLATIONS_BASE_URL,
    private val registrationsBaseUrl: String = FCM_REGISTRATIONS_BASE_URL,
    private val projectId: String = PROJECT_ID,
    private val appId: String = APP_ID,
    private val apiKey: String = API_KEY,
    private val androidPackage: String = ANDROID_PACKAGE,
    private val androidCertSha1: String = ANDROID_CERT_SHA1,
    private val vapidKey: String = GCM_SERVER_KEY_B64,
    private val httpClient: OkHttpClient = OkHttpClient(),
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val random = SecureRandom()

    suspend fun checkinOrRegister(
        existing: FcmCredentialsBundle?,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): Pair<FcmCredentialsBundle, Boolean> {
        if (existing != null && hasUsableRegistration(existing)) {
            val existingId = existing.gcm.androidId
            val existingToken = existing.gcm.securityToken
            val checkin = runCatching { checkin(existingId, existingToken, retries = 2, timeoutMs = timeoutMs) }.getOrNull()
            if (checkin != null && checkin.androidId == existingId && checkin.securityToken == existingToken) {
                return existing to false
            }
            if (checkin != null) {
                val refreshed = registerWithCheckin(checkin, timeoutMs)
                return refreshed to true
            }
        }
        return registerFresh(timeoutMs) to true
    }

    suspend fun registerFresh(timeoutMs: Long = DEFAULT_TIMEOUT_MS): FcmCredentialsBundle {
        val checkin = checkin(existingAndroidId = null, existingSecurityToken = null, retries = 3, timeoutMs = timeoutMs)
        return registerWithCheckin(checkin, timeoutMs)
    }

    suspend fun registerWithCheckin(
        checkin: CheckinResult,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): FcmCredentialsBundle {
        val keys = generateWebPushKeys()
        val gcm = registerGcm(checkin.androidId, checkin.securityToken, retries = 3, timeoutMs = timeoutMs)
        val installation = installFcm(timeoutMs)
        val registration = registerFcm(gcm.token, installation, keys, retries = 2, timeoutMs = timeoutMs)
        return FcmCredentialsBundle(
            gcm = gcm,
            fcm = FcmState(installation = installation, registration = registration),
            keys = keys,
            config = FcmBundleConfig(
                bundleId = androidPackage,
                projectId = projectId,
                vapidKey = vapidKey,
            ),
        )
    }

    suspend fun checkin(
        existingAndroidId: String? = null,
        existingSecurityToken: String? = null,
        retries: Int = 3,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): CheckinResult {
        var androidIdBits = existingAndroidId?.let(::parsePositiveUint64BitsOrNull)
        var securityTokenBits = existingSecurityToken?.let(::parsePositiveUint64BitsOrNull)
        val maxAttempts = retries.coerceAtLeast(1)
        var lastError: Throwable? = null

        for (attempt in 1..maxAttempts) {
            try {
                val payload = FindHubProtos.encodeAndroidCheckinRequest(
                    androidId = androidIdBits,
                    securityToken = securityTokenBits,
                )
                val request = Request.Builder()
                    .url(checkinUrl)
                    .header("Content-Type", "application/x-protobuf")
                    .post(payload.toRequestBody("application/x-protobuf".toMediaType()))
                    .build()

                val parsed = clientWithTimeout(timeoutMs).newCall(request).execute().use { response ->
                    if (response.code != 200) {
                        GpsOAuthClient.checkHttpResponse(response, stageLabel = "gcm-checkin")
                    }
                    val bytes = GpsOAuthClient.readBodyBounded(response)
                    FindHubProtos.decodeAndroidCheckinResponse(bytes)
                }
                if (parsed.androidId != 0L && parsed.securityToken != 0L) {
                    return CheckinResult(
                        androidId = java.lang.Long.toUnsignedString(parsed.androidId),
                        securityToken = java.lang.Long.toUnsignedString(parsed.securityToken),
                    )
                }
                lastError = FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Missing checkin identifiers")
            } catch (e: FindHubFailure) {
                if (e.code == FindHubFailureCode.RATE_LIMITED) throw e
                lastError = e
            } catch (e: SocketTimeoutException) {
                lastError = FindHubFailure(FindHubFailureCode.TIMEOUT, message = "GCM checkin timed out", cause = e)
            } catch (e: IOException) {
                lastError = FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "GCM checkin failed", cause = e)
            } catch (e: IllegalArgumentException) {
                lastError = FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Invalid GCM checkin response", cause = e)
            }
            // Retry without reusing prior android_id / security_token.
            androidIdBits = null
            securityTokenBits = null
            if (attempt < maxAttempts) delay(retryDelayMs(timeoutMs))
        }
        throw (lastError as? FindHubFailure)
            ?: FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "GCM checkin failed", cause = lastError)
    }

    suspend fun registerGcm(
        androidId: String,
        securityToken: String,
        retries: Int = 3,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): GcmCredentials {
        val gcmAppId = "wp:$androidPackage#${UUID.randomUUID()}"
        val form = FormBody.Builder()
            .add("app", "org.chromium.linux")
            .add("X-subtype", gcmAppId)
            .add("device", androidId)
            .add("sender", GCM_SERVER_KEY_B64)
            .build()

        val maxAttempts = retries.coerceAtLeast(1)
        var lastError: Throwable? = null

        for (attempt in 1..maxAttempts) {
            try {
                val request = Request.Builder()
                    .url(registerUrl)
                    .header("Authorization", "AidLogin $androidId:$securityToken")
                    .header("Content-Type", "application/x-www-form-urlencoded")
                    .post(form)
                    .build()

                val text = clientWithTimeout(timeoutMs).newCall(request).execute().use { response ->
                    GpsOAuthClient.checkHttpResponse(response, stageLabel = "gcm-register")
                    GpsOAuthClient.readBodyBounded(response).toString(Charsets.UTF_8).trim()
                }
                if (text.startsWith("Error") || "Error=" in text || '=' !in text) {
                    lastError = FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "GCM register rejected")
                } else {
                    val key = text.substringBefore('=').trim()
                    val token = text.substringAfter('=').trim()
                    if (key != "Error" && token.isNotEmpty()) {
                        return GcmCredentials(
                            androidId = androidId,
                            securityToken = securityToken,
                            appId = gcmAppId,
                            token = token,
                        )
                    }
                    lastError = FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Empty GCM registration token")
                }
            } catch (e: FindHubFailure) {
                if (e.code == FindHubFailureCode.RATE_LIMITED) throw e
                lastError = e
            } catch (e: SocketTimeoutException) {
                lastError = FindHubFailure(FindHubFailureCode.TIMEOUT, message = "GCM register timed out", cause = e)
            } catch (e: IOException) {
                lastError = FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "GCM register failed", cause = e)
            }
            if (attempt < maxAttempts) delay(retryDelayMs(timeoutMs))
        }
        throw (lastError as? FindHubFailure)
            ?: FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "GCM register failed", cause = lastError)
    }

    fun installFcm(timeoutMs: Long = DEFAULT_TIMEOUT_MS): FcmInstallation {
        val fidBytes = ByteArray(17)
        random.nextBytes(fidBytes)
        fidBytes[0] = (0x70 or (fidBytes[0].toInt() and 0x0F)).toByte()
        val fid = Base64.getUrlEncoder().withoutPadding().encodeToString(fidBytes)

        val payload = buildJsonObject {
            put("appId", appId)
            put("authVersion", AUTH_VERSION)
            put("fid", fid)
            put("sdkVersion", SDK_VERSION)
        }.toString()

        val url = "${installationsBaseUrl.trimEnd('/')}/projects/$projectId/installations"
        val request = Request.Builder()
            .url(url)
            .header("x-firebase-client", heartbeatHeader())
            .header("x-goog-api-key", apiKey)
            .header("X-Android-Package", androidPackage)
            .header("X-Android-Cert", normalizeSha1(androidCertSha1))
            .header("Content-Type", "application/json")
            .post(payload.toRequestBody("application/json".toMediaType()))
            .build()

        return try {
            clientWithTimeout(timeoutMs).newCall(request).execute().use { response ->
                GpsOAuthClient.checkHttpResponse(response, stageLabel = "fis-install")
                val body = GpsOAuthClient.readBodyBounded(response).toString(Charsets.UTF_8)
                val root = json.parseToJsonElement(body).jsonObject
                val authToken = root["authToken"]?.jsonObject
                    ?: throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Missing authToken in FIS response")
                val token = authToken["token"]?.jsonPrimitive?.takeIf { it.isString }?.content.orEmpty()
                val refreshToken = root["refreshToken"]?.jsonPrimitive?.takeIf { it.isString }?.content.orEmpty()
                val responseFid = root["fid"]?.jsonPrimitive?.takeIf { it.isString }?.content.orEmpty()
                val expiresInRaw = authToken["expiresIn"]?.jsonPrimitive?.content
                val expiresIn = parseExpiresInSeconds(expiresInRaw)
                if (token.isBlank() || refreshToken.isBlank() || responseFid.isBlank()) {
                    throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Incomplete FIS installation response")
                }
                FcmInstallation(
                    token = token,
                    refreshToken = refreshToken,
                    fid = responseFid,
                    expiresIn = expiresIn,
                    createdAt = System.currentTimeMillis() / 1000.0,
                )
            }
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: SocketTimeoutException) {
            throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "FIS install timed out", cause = e)
        } catch (e: IOException) {
            throw FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "FIS install failed", cause = e)
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Invalid FIS response", cause = e)
        }
    }

    suspend fun registerFcm(
        gcmToken: String,
        installation: FcmInstallation,
        keys: WebPushKeys,
        retries: Int = 2,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): FcmRegistration {
        if (gcmToken.isBlank() || installation.token.isBlank()) {
            throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Incomplete FCM registration inputs")
        }
        val includeVapid = vapidKey.isNotBlank() && vapidKey != GCM_SERVER_KEY_B64
        val payload = buildJsonObject {
            put(
                "web",
                buildJsonObject {
                    if (includeVapid) {
                        put("applicationPubKey", vapidKey)
                    }
                    put("auth", keys.secret)
                    put("endpoint", FCM_SEND_URL + gcmToken)
                    put("p256dh", keys.public)
                },
            )
        }.toString()

        val url = "${registrationsBaseUrl.trimEnd('/')}/projects/$projectId/registrations"
        val maxAttempts = retries.coerceAtLeast(1)
        var lastError: Throwable? = null

        for (attempt in 1..maxAttempts) {
            try {
                val request = Request.Builder()
                    .url(url)
                    .header("x-goog-api-key", apiKey)
                    .header("x-goog-firebase-installations-auth", installation.token)
                    .header("X-Android-Package", androidPackage)
                    .header("X-Android-Cert", normalizeSha1(androidCertSha1))
                    .header("Content-Type", "application/json")
                    .post(payload.toRequestBody("application/json".toMediaType()))
                    .build()

                return clientWithTimeout(timeoutMs).newCall(request).execute().use { response ->
                    GpsOAuthClient.checkHttpResponse(response, stageLabel = "fcm-register")
                    val body = GpsOAuthClient.readBodyBounded(response).toString(Charsets.UTF_8)
                    val root = json.parseToJsonElement(body) as? JsonObject
                        ?: throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Invalid FCM registration JSON")
                    val token = (root["token"] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
                    val name = (root["name"] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
                    if (token.isBlank()) {
                        throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "FCM registration missing token")
                    }
                    FcmRegistration(token = token, name = name)
                }
            } catch (e: FindHubFailure) {
                if (e.code == FindHubFailureCode.RATE_LIMITED) throw e
                lastError = e
            } catch (e: SocketTimeoutException) {
                lastError = FindHubFailure(FindHubFailureCode.TIMEOUT, message = "FCM registration timed out", cause = e)
            } catch (e: IOException) {
                lastError = FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "FCM registration failed", cause = e)
            } catch (e: Exception) {
                lastError = FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Invalid FCM registration response", cause = e)
            }
            if (attempt < maxAttempts) delay(retryDelayMs(timeoutMs))
        }
        throw (lastError as? FindHubFailure)
            ?: FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "FCM registration failed", cause = lastError)
    }

    fun generateWebPushKeys(): WebPushKeys {
        val kpg = KeyPairGenerator.getInstance("EC")
        kpg.initialize(ECGenParameterSpec("secp256r1"), random)
        val pair = kpg.generateKeyPair()
        val pub = pair.public as ECPublicKey
        val uncompressed = ByteArray(65)
        uncompressed[0] = 0x04
        val xBytes = pub.w.affineX.toFixedUnsignedBytes(32)
        val yBytes = pub.w.affineY.toFixedUnsignedBytes(32)
        System.arraycopy(xBytes, 0, uncompressed, 1, 32)
        System.arraycopy(yBytes, 0, uncompressed, 33, 32)

        val secret = ByteArray(16)
        random.nextBytes(secret)

        val encoder = Base64.getUrlEncoder()
        return WebPushKeys(
            public = encoder.encodeToString(uncompressed),
            private = encoder.encodeToString(pair.private.encoded),
            secret = encoder.encodeToString(secret),
        )
    }

    private fun heartbeatHeader(): String {
        val jsonBytes = """{"heartbeats":[],"version":2}""".toByteArray(Charsets.UTF_8)
        return Base64.getEncoder().encodeToString(jsonBytes)
    }

    private fun clientWithTimeout(timeoutMs: Long): OkHttpClient {
        val bounded = timeoutMs.coerceAtLeast(1_000L)
        return httpClient.newBuilder()
            .connectTimeout(bounded, TimeUnit.MILLISECONDS)
            .readTimeout(bounded, TimeUnit.MILLISECONDS)
            .writeTimeout(bounded, TimeUnit.MILLISECONDS)
            .callTimeout(bounded, TimeUnit.MILLISECONDS)
            .build()
    }

    private fun retryDelayMs(timeoutMs: Long): Long = (timeoutMs / 4L).coerceIn(50L, 500L)

    companion object {
        const val PROJECT_ID = "google.com:api-project-289722593072"
        const val APP_ID = "1:289722593072:android:3cfcf5bc359f0308"
        const val API_KEY = "AIzaSyD_gko3P392v6how2H7UpdeXQ0v2HLettc"
        const val ANDROID_PACKAGE = "com.google.android.apps.adm"
        const val ANDROID_CERT_SHA1 = "38918a453d07199354f8b19af05ec6562ced5788"
        const val GCM_SERVER_KEY_B64 =
            "BDOU99-h67HcA6JeFXHbSNMu7e2yNNu3RzoMj8TM4W88jITfq7ZmPvIM1Iv-4_l2LxQcYwhqby2xGpWwzjfAnG4"
        const val AUTH_VERSION = "FIS_v2"
        const val SDK_VERSION = "w:0.6.6"
        const val MCS_VERSION = 41
        const val MCS_HOST = "mtalk.google.com"
        const val MCS_PORT = 5228

        const val GCM_CHECKIN_URL = "https://android.clients.google.com/checkin"
        const val GCM_REGISTER_URL = "https://android.clients.google.com/c2dm/register3"
        const val FCM_INSTALLATIONS_BASE_URL = "https://firebaseinstallations.googleapis.com/v1/"
        const val FCM_REGISTRATIONS_BASE_URL = "https://fcmregistrations.googleapis.com/v1/"
        const val FCM_SEND_URL = "https://fcm.googleapis.com/fcm/send/"
        const val DEFAULT_TIMEOUT_MS = 15_000L

        internal fun parseExpiresInSeconds(raw: String?): Long {
            if (raw.isNullOrBlank()) return 0L
            val numeric = raw.trim().removeSuffix("s").removeSuffix("S").trim()
            return numeric.toDoubleOrNull()?.takeIf { it.isFinite() && it >= 0.0 }?.toLong() ?: 0L
        }

        internal fun normalizeSha1(value: String): String {
            val hex = value.replace(":", "").replace(" ", "").trim().lowercase()
            require(hex.length == 40 && hex.all { it in '0'..'9' || it in 'a'..'f' }) {
                "Invalid SHA-1 fingerprint"
            }
            return hex
        }

        internal fun parsePositiveUint64BitsOrNull(value: String): Long? {
            if (value.isEmpty() || !value.all { it in '0'..'9' }) return null
            val bits = runCatching { java.lang.Long.parseUnsignedLong(value) }.getOrNull() ?: return null
            return if (bits == 0L) null else bits
        }

        internal fun hasUsableRegistration(bundle: FcmCredentialsBundle): Boolean =
            parsePositiveUint64BitsOrNull(bundle.gcm.androidId) != null &&
                parsePositiveUint64BitsOrNull(bundle.gcm.securityToken) != null &&
                bundle.gcm.appId.isNotBlank() &&
                bundle.gcm.token.isNotBlank() &&
                bundle.fcm.registration.token.isNotBlank() &&
                bundle.fcm.installation.token.isNotBlank() &&
                bundle.fcm.installation.refreshToken.isNotBlank() &&
                bundle.keys.public.isNotBlank() &&
                bundle.keys.private.isNotBlank() &&
                bundle.keys.secret.isNotBlank()
    }
}

private fun java.math.BigInteger.toFixedUnsignedBytes(length: Int): ByteArray {
    val raw = toByteArray()
    return when {
        raw.size == length -> raw
        raw.size == length + 1 && raw[0] == 0.toByte() -> raw.copyOfRange(1, raw.size)
        raw.size < length -> ByteArray(length - raw.size) + raw
        else -> raw.copyOfRange(raw.size - length, raw.size)
    }
}
