package com.tagtrail.findhub

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPInputStream

/**
 * Pure-Kotlin Spot gRPC-over-HTTP/2 client matching `vendor/GoogleFindMyTools/SpotApi/spot_request.py`.
 */
class SpotClient(
    private val baseUrl: String = SPOT_BASE_URL,
    private val httpClient: OkHttpClient = defaultSpotHttpClient(),
) {
    fun getEidInfo(
        spotBearerToken: String,
        ownerKeyVersion: Int = -1,
        hasOwnerKeyVersion: Boolean = true,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
    ): FindHubProtos.GetEidInfoResponse {
        val requestProto = FindHubProtos.encodeGetEidInfoRequest(ownerKeyVersion, hasOwnerKeyVersion)
        val responseProto = postUnary(METHOD_GET_EID_INFO, spotBearerToken, requestProto, timeoutMs)
        return try {
            FindHubProtos.decodeGetEidInfoResponse(responseProto)
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Invalid Spot EID response", cause = e)
        }
    }

    fun postUnary(
        method: String,
        spotBearerToken: String,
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

        val url = "${baseUrl.trimEnd('/')}/$method"
        val framed = frameGrpc(payload)
        val request = Request.Builder()
            .url(url)
            .header("User-Agent", USER_AGENT)
            .header("Content-Type", "application/grpc")
            .header("Te", "trailers")
            .header("Authorization", "Bearer $spotBearerToken")
            .header("Grpc-Accept-Encoding", "gzip")
            .post(framed.toRequestBody("application/grpc".toMediaType()))
            .build()

        return try {
            client.newCall(request).execute().use { response ->
                GpsOAuthClient.checkHttpResponse(response, stageLabel = "spot-grpc")
                checkGrpcStatus(response.header("grpc-status"))
                val encoding = response.header("grpc-encoding")?.trim()?.lowercase()
                val rawBody = GpsOAuthClient.readBodyBounded(response, GpsOAuthClient.MAX_RESPONSE_BYTES)
                val trailers = runCatching { response.trailers() }.getOrNull()
                checkGrpcStatus(trailers?.get("grpc-status"))
                unframeGrpc(rawBody, encoding)
            }
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: SocketTimeoutException) {
            throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "Spot request timed out", cause = e)
        } catch (e: IOException) {
            throw FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "Spot request failed", cause = e)
        }
    }

    companion object {
        const val SPOT_BASE_URL = "https://spot-pa.googleapis.com/google.internal.spot.v1.SpotService/"
        const val METHOD_GET_EID_INFO = "GetEidInfoForE2eeDevices"
        const val USER_AGENT = "com.google.android.gms/244433022 grpc-java-cronet/1.69.0-SNAPSHOT"
        const val DEFAULT_TIMEOUT_MS = 15_000L

        fun defaultSpotHttpClient(): OkHttpClient = OkHttpClient.Builder()
            .protocols(listOf(Protocol.HTTP_2, Protocol.HTTP_1_1))
            .build()

        internal fun frameGrpc(payload: ByteArray): ByteArray {
            val out = ByteArray(5 + payload.size)
            out[0] = 0
            val len = payload.size
            out[1] = ((len ushr 24) and 0xFF).toByte()
            out[2] = ((len ushr 16) and 0xFF).toByte()
            out[3] = ((len ushr 8) and 0xFF).toByte()
            out[4] = (len and 0xFF).toByte()
            System.arraycopy(payload, 0, out, 5, len)
            return out
        }

        internal fun unframeGrpc(
            frame: ByteArray,
            grpcEncoding: String?,
            maxBytes: Int = GpsOAuthClient.MAX_RESPONSE_BYTES,
        ): ByteArray {
            if (frame.size < 5 || frame.size > maxBytes) {
                throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Invalid gRPC frame size")
            }
            val compressed = frame[0].toInt() and 0xFF
            if (compressed != 0 && compressed != 1) {
                throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Invalid gRPC compression flag")
            }
            val lengthLong = ((frame[1].toLong() and 0xFFL) shl 24) or
                ((frame[2].toLong() and 0xFFL) shl 16) or
                ((frame[3].toLong() and 0xFFL) shl 8) or
                (frame[4].toLong() and 0xFFL)
            if (lengthLong > maxBytes.toLong() || 5L + lengthLong > frame.size.toLong()) {
                throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Truncated gRPC frame")
            }
            val slice = frame.copyOfRange(5, 5 + lengthLong.toInt())
            if (compressed == 0) return slice
            if (grpcEncoding != "gzip") {
                throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Unsupported gRPC encoding")
            }
            return decompressGzipBounded(slice, maxBytes)
        }

        internal fun decompressGzipBounded(compressed: ByteArray, maxBytes: Int): ByteArray = try {
            GZIPInputStream(ByteArrayInputStream(compressed)).use { gzip ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                var total = 0
                while (true) {
                    val read = gzip.read(buffer)
                    if (read == -1) break
                    total += read
                    if (total > maxBytes) {
                        throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Decompressed gRPC payload exceeds limit")
                    }
                    out.write(buffer, 0, read)
                }
                out.toByteArray()
            }
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: IOException) {
            throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Malformed gzip gRPC payload", cause = e)
        }

        internal fun checkGrpcStatus(rawStatus: String?) {
            val status = rawStatus?.trim()?.takeIf { it.isNotEmpty() } ?: return
            if (status == "0") return
            when (status) {
                "7", "16" -> throw FindHubFailure(
                    FindHubFailureCode.AUTHENTICATION_REQUIRED,
                    message = "spot-grpc: gRPC status $status",
                )
                "8" -> throw FindHubFailure(
                    FindHubFailureCode.RATE_LIMITED,
                    message = "spot-grpc: gRPC status $status",
                )
                "4", "13", "14" -> throw FindHubFailure(
                    FindHubFailureCode.NETWORK_UNAVAILABLE,
                    message = "spot-grpc: gRPC status $status",
                )
                else -> throw FindHubFailure(
                    FindHubFailureCode.PROTOCOL_ERROR,
                    message = "spot-grpc: gRPC status $status",
                )
            }
        }
    }
}
