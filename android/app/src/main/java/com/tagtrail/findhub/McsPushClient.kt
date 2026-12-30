package com.tagtrail.findhub

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.Closeable
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.SocketFactory
import javax.net.ssl.SSLSocketFactory

/**
 * TLS MCS v41 push client for `mtalk.google.com:5228`.
 *
 * Frame format:
 * - First packet (both directions): `[version][tag][varint32 len][proto]`
 * - Subsequent packets: `[tag][varint32 len][proto]`
 *
 * Malformed push payloads are dropped safely without tearing down the socket.
 */
class McsPushClient(
    private val credentials: FcmCredentialsBundle,
    private val onPayload: (ByteArray) -> Unit,
    private val host: String = FcmRegisterClient.MCS_HOST,
    private val port: Int = FcmRegisterClient.MCS_PORT,
    private val socketFactory: SocketFactory = SSLSocketFactory.getDefault(),
) : Closeable {
    private val writeLock = Any()
    private val closed = AtomicBoolean(false)
    @Volatile private var socket: Socket? = null
    @Volatile private var input: InputStream? = null
    @Volatile private var output: OutputStream? = null
    @Volatile private var firstOutbound = true
    @Volatile private var firstInbound = true
    @Volatile private var inputStreamId = 0
    @Volatile private var lastStreamIdReported = -1
    @Volatile var isStarted: Boolean = false
        private set
    @Volatile var isStopped: Boolean = false
        private set

    private var readerThread: Thread? = null
    private val loginResult = CompletableDeferred<Unit>()

    suspend fun connectAndLogin(connectTimeoutMs: Long = 10_000L) {
        val boundedConnect = connectTimeoutMs.coerceIn(500L, 15_000L).toInt()
        withContext(Dispatchers.IO) {
            try {
                val s = socketFactory.createSocket()
                s.connect(InetSocketAddress(host, port), boundedConnect)
                s.soTimeout = READ_POLL_TIMEOUT_MS
                socket = s
                input = s.getInputStream()
                output = s.getOutputStream()
                firstOutbound = true
                firstInbound = true
                inputStreamId = 0
                lastStreamIdReported = -1

                val loginBytes = FindHubProtos.encodeLoginRequest(
                    androidIdDecimal = credentials.gcm.androidId,
                    securityTokenDecimal = credentials.gcm.securityToken,
                )
                sendFrame(FindHubProtos.MCS_LOGIN_REQUEST, loginBytes)

                readerThread = Thread({ readLoop() }, "tagtrail-mcs").apply {
                    isDaemon = true
                    start()
                }
            } catch (e: SocketTimeoutException) {
                markStopped()
                throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "MCS connect timed out", cause = e)
            } catch (e: IOException) {
                markStopped()
                throw FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "MCS connect failed", cause = e)
            } catch (e: Exception) {
                markStopped()
                throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "MCS login failed", cause = e)
            }
        }
        loginResult.await()
    }

    private fun readLoop() {
        val stream = input ?: run {
            failLogin(FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "MCS input unavailable"))
            markStopped()
            return
        }
        try {
            while (!closed.get()) {
                val frame = try {
                    readFrame(stream)
                } catch (_: SocketTimeoutException) {
                    continue
                }
                if (frame == null) {
                    failLogin(FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "MCS connection closed"))
                    break
                }
                val (tag, bytes) = frame
                handleFrame(tag, bytes)
            }
        } catch (e: IOException) {
            if (!closed.get()) {
                failLogin(FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "MCS read error", cause = e))
            }
        } catch (e: Exception) {
            if (!closed.get()) {
                failLogin(FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "MCS protocol error", cause = e))
            }
        } finally {
            markStopped()
            runCatching { socket?.close() }
        }
    }

    private fun handleFrame(tag: Int, bytes: ByteArray) {
        inputStreamId += 1
        val message = runCatching { FindHubProtos.decodeMcsMessage(tag, bytes) }.getOrNull() ?: return
        when (message) {
            is FindHubProtos.McsMessage.LoginResponse -> {
                if (message.error != null) {
                    failLogin(FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "MCS login rejected"))
                    close()
                } else {
                    isStarted = true
                    loginResult.complete(Unit)
                }
            }
            is FindHubProtos.McsMessage.HeartbeatPing -> {
                val ack = FindHubProtos.encodeHeartbeatAck(nextLastStreamIdOrNull())
                runCatching { sendFrame(FindHubProtos.MCS_HEARTBEAT_ACK, ack) }
            }
            is FindHubProtos.McsMessage.HeartbeatAck -> Unit
            is FindHubProtos.McsMessage.IqStanza -> Unit
            is FindHubProtos.McsMessage.Close -> {
                failLogin(FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "MCS server closed stream"))
                close()
            }
            is FindHubProtos.McsMessage.StreamErrorStanza -> {
                failLogin(FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "MCS stream error"))
                close()
            }
            is FindHubProtos.McsMessage.DataMessageStanza -> {
                handleDataMessage(message)
            }
        }
    }

    private fun handleDataMessage(message: FindHubProtos.McsMessage.DataMessageStanza) {
        try {
            if (message.appDataValue("message_type") != "deleted_messages") {
                val cryptoKey = message.appDataValue("crypto-key")
                val encryption = message.appDataValue("encryption")
                if (!cryptoKey.isNullOrBlank() && !encryption.isNullOrBlank() && message.rawData.isNotEmpty()) {
                    val decrypted = WebPushEce.decryptAesGcmDraft(
                        rawData = message.rawData,
                        cryptoKeyHeader = cryptoKey,
                        encryptionHeader = encryption,
                        keys = credentials.keys,
                    )
                    val payload = WebPushEce.extractFcmPayload(decrypted)
                    if (payload != null && payload.isNotEmpty()) {
                        onPayload(payload)
                    }
                }
            }
        } catch (_: Exception) {
            // Drop malformed push payloads without tearing down the MCS socket.
        }
        if (message.persistentId.isNotEmpty()) {
            val ack = FindHubProtos.encodeSelectiveAckIq(message.persistentId)
            runCatching { sendFrame(FindHubProtos.MCS_IQ_STANZA, ack) }
        }
    }

    private fun sendFrame(tag: Int, payload: ByteArray) {
        val out = output ?: throw IOException("MCS socket not connected")
        synchronized(writeLock) {
            if (closed.get()) throw IOException("MCS socket closed")
            if (firstOutbound) {
                out.write(FcmRegisterClient.MCS_VERSION)
                firstOutbound = false
            }
            out.write(tag)
            out.write(ProtoWire.encodeRawVarint(payload.size.toLong()))
            out.write(payload)
            out.flush()
        }
    }

    private fun readFrame(stream: InputStream): Pair<Int, ByteArray>? {
        val tag: Int
        if (firstInbound) {
            val version = stream.read()
            if (version < 0) return null
            if (version < FcmRegisterClient.MCS_VERSION && version != 38) {
                throw IOException("Unsupported MCS version: $version")
            }
            val nextTag = readByteFully(stream)
            firstInbound = false
            tag = nextTag
        } else {
            val first = stream.read()
            if (first < 0) return null
            tag = first
        }
        val length = readVarint32(stream)
        if (length < 0 || length > MAX_FRAME_BYTES) {
            throw IOException("Invalid MCS frame length: $length")
        }
        val buf = ByteArray(length)
        var offset = 0
        while (offset < length) {
            val read = stream.read(buf, offset, length - offset)
            if (read < 0) throw EOFException("Truncated MCS frame")
            offset += read
        }
        return tag to buf
    }

    private fun readByteFully(stream: InputStream): Int {
        val b = stream.read()
        if (b < 0) throw EOFException("Unexpected EOF reading MCS header")
        return b
    }

    private fun readVarint32(stream: InputStream): Int {
        var result = 0
        var shift = 0
        while (shift < 35) {
            val b = readByteFully(stream)
            result = result or ((b and 0x7F) shl shift)
            if ((b and 0x80) == 0) {
                if (shift == 28 && (b and 0x7F) > 0x07) {
                    throw IOException("MCS frame length overflow")
                }
                return result
            }
            shift += 7
        }
        throw IOException("MCS varint32 overflow")
    }

    private fun nextLastStreamIdOrNull(): Int? {
        val current = inputStreamId
        return if (current != lastStreamIdReported) {
            lastStreamIdReported = current
            current
        } else {
            null
        }
    }

    private fun failLogin(error: FindHubFailure) {
        if (!loginResult.isCompleted) {
            loginResult.completeExceptionally(error)
        }
    }

    private fun markStopped() {
        isStarted = false
        isStopped = true
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        markStopped()
        failLogin(FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "MCS client closed"))
        runCatching { socket?.close() }
        socket = null
        input = null
        output = null
    }

    companion object {
        const val MAX_FRAME_BYTES = 4 * 1024 * 1024
        private const val READ_POLL_TIMEOUT_MS = 500
    }
}
