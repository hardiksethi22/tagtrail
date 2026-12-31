package com.tagtrail.findhub

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.UUID
import java.util.concurrent.TimeUnit

/**
 * Pure-Kotlin Nova API client matching `vendor/GoogleFindMyTools/NovaApi/nova_request.py`.
 */
class NovaClient(
    private val baseUrl: String = NOVA_BASE_URL,
    private val httpClient: OkHttpClient = OkHttpClient(),
) {
    fun listDevices(
        admBearerToken: String,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): List<FindHubProtos.DeviceMetadata> {
        val requestBytes = FindHubProtos.encodeDevicesListRequest(UUID.randomUUID().toString())
        val responseBytes = post(SCOPE_LIST_DEVICES, admBearerToken, requestBytes, timeoutMs)
        return try {
            FindHubProtos.decodeDevicesList(responseBytes)
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Invalid devices list response", cause = e)
        }
    }

    fun executeAction(
        admBearerToken: String,
        payload: ByteArray,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): ByteArray = post(SCOPE_EXECUTE_ACTION, admBearerToken, payload, timeoutMs)

    fun post(
        scope: String,
        admBearerToken: String,
        payload: ByteArray,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): ByteArray {
        val boundedTimeout = timeoutMs.coerceAtLeast(1_000L)
        val client = httpClient.newBuilder()
            .connectTimeout(boundedTimeout, TimeUnit.MILLISECONDS)
            .readTimeout(boundedTimeout, TimeUnit.MILLISECONDS)
            .writeTimeout(boundedTimeout, TimeUnit.MILLISECONDS)
            .callTimeout(boundedTimeout, TimeUnit.MILLISECONDS)
            .build()

        val url = "${baseUrl.trimEnd('/')}/$scope"
        val request = Request.Builder()
            .url(url)
            .header("Content-Type", CONTENT_TYPE)
            .header("Authorization", "Bearer $admBearerToken")
            .header("Accept-Language", "en-US")
            .header("User-Agent", USER_AGENT)
            .post(payload.toRequestBody(CONTENT_TYPE.toMediaType()))
            .build()

        return try {
            client.newCall(request).execute().use { response ->
                GpsOAuthClient.checkHttpResponse(response, stageLabel = "nova")
                GpsOAuthClient.readBodyBounded(response, GpsOAuthClient.MAX_RESPONSE_BYTES)
            }
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: SocketTimeoutException) {
            throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "Nova request timed out", cause = e)
        } catch (e: IOException) {
            throw FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "Nova request failed", cause = e)
        }
    }

    companion object {
        const val NOVA_BASE_URL = "https://android.googleapis.com/nova/"
        const val SCOPE_LIST_DEVICES = "nbe_list_devices"
        const val SCOPE_EXECUTE_ACTION = "nbe_execute_action"
        const val CONTENT_TYPE = "application/x-www-form-urlencoded; charset=UTF-8"
        const val USER_AGENT = "fmd/20006320; gzip"
        const val DEFAULT_TIMEOUT_MS = 15_000L
    }
}
