package com.tagtrail.findhub

import com.tagtrail.core.DevicePollBatch
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingKind
import com.tagtrail.core.TrackerDevice
import com.tagtrail.core.WebAuthPayload
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.SocketFactory
import javax.net.ssl.SSLSocketFactory
import kotlin.math.max
import kotlin.math.min

interface CredentialPersistence {
    fun load(): FindHubCredentialBundle?
    fun save(bundle: FindHubCredentialBundle)
    fun clear()
}

data class NormalizedUpdateResult(
    val sightings: List<Sighting>,
    val rejectedCount: Int,
    val ownerKeyVersionMismatch: Boolean = false,
)

/**
 * Pure-Kotlin standalone Google Find Hub client orchestrating OAuth, GCM/FCM registration,
 * MCS push delivery, Nova device/location requests, Spot E2EE owner-key retrieval,
 * and end-to-end location report decryption.
 */
class FindHubClient(
    private val credentialPersistence: CredentialPersistence,
    private val gpsOAuthClient: GpsOAuthClient = GpsOAuthClient(),
    private val fcmRegisterClient: FcmRegisterClient = FcmRegisterClient(),
    private val novaClient: NovaClient = NovaClient(),
    private val spotClient: SpotClient = SpotClient(),
    private val mcsHost: String = FcmRegisterClient.MCS_HOST,
    private val mcsPort: Int = FcmRegisterClient.MCS_PORT,
    private val mcsSocketFactory: SocketFactory = SSLSocketFactory.getDefault(),
    private val monotonicMs: () -> Long = { System.nanoTime() / 1_000_000L },
    private val nowWallMs: () -> Long = { System.currentTimeMillis() },
) {
    fun fetchUnlockUrl(): Result<String> = runCatching {
        FindHubCrypto.buildUnlockUrl()
    }

    suspend fun authenticateWeb(
        auth: WebAuthPayload,
        onStage: (String) -> Unit = {},
        timeoutMs: Long = AUTH_TIMEOUT_MS,
    ): Result<FindHubCredentialBundle> = withContext(Dispatchers.IO) {
        try {
            val deadline = monotonicMs() + timeoutMs
            onStage("registering-push")
            val fcmCreds = fcmRegisterClient.registerFresh(timeoutMs = remainingMs(deadline, 15_000L))

            onStage("exchanging-token")
            val exchanged = gpsOAuthClient.exchangeToken(
                username = auth.username.trim(),
                oauthToken = auth.oauthToken.trim(),
                androidId = fcmCreds.gcm.androidId,
                timeoutMs = remainingMs(deadline, 15_000L),
            )
            val resolvedEmail = exchanged.email ?: auth.username.trim()
            if (resolvedEmail.isBlank()) {
                throw FindHubFailure(FindHubFailureCode.AUTHENTICATION_REQUIRED, message = "Google did not return an account email")
            }

            onStage("unlocking-keys")
            val sharedKeyBytes = FindHubCrypto.parseVaultSharedKeys(auth.vaultKeys)
            val draftBundle = FindHubCredentialBundle(
                username = resolvedEmail,
                aasToken = exchanged.aasToken,
                fcmCredentials = fcmCreds,
                sharedKeyHex = FindHubCrypto.bytesToHex(sharedKeyBytes),
                ownerKeyHex = null,
            )
            SecretsJsonImporter.validate(draftBundle)

            // Verify Nova OAuth and fetch+decrypt Spot owner key BEFORE persisting atomically.
            gpsOAuthClient.performNovaOAuth(
                username = draftBundle.username,
                aasToken = draftBundle.aasToken,
                androidId = draftBundle.fcmCredentials.gcm.androidId,
                timeoutMs = remainingMs(deadline, 15_000L),
            )
            val (ownerKeyBytes, _) = fetchAndDecryptOwnerKey(draftBundle, deadline)
            val finalBundle = draftBundle.copy(ownerKeyHex = FindHubCrypto.bytesToHex(ownerKeyBytes))
            credentialPersistence.save(finalBundle)
            Result.success(finalBundle)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            Result.failure(wrapFailure(e))
        }
    }

    suspend fun importSecrets(
        jsonContent: String,
        onStage: (String) -> Unit = {},
        timeoutMs: Long = AUTH_TIMEOUT_MS,
    ): Result<FindHubCredentialBundle> = withContext(Dispatchers.IO) {
        try {
            val deadline = monotonicMs() + timeoutMs
            val imported = SecretsJsonImporter.parse(jsonContent).getOrThrow()

            onStage("exchanging-token")
            gpsOAuthClient.performNovaOAuth(
                username = imported.username,
                aasToken = imported.aasToken,
                androidId = imported.fcmCredentials.gcm.androidId,
                timeoutMs = remainingMs(deadline, 15_000L),
            )

            onStage("unlocking-keys")
            val finalBundle = if (imported.ownerKeyHex.isNullOrEmpty()) {
                val (ownerKeyBytes, _) = fetchAndDecryptOwnerKey(imported, deadline)
                imported.copy(ownerKeyHex = FindHubCrypto.bytesToHex(ownerKeyBytes))
            } else {
                imported
            }
            credentialPersistence.save(finalBundle)
            Result.success(finalBundle)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            Result.failure(wrapFailure(e))
        }
    }

    suspend fun listDevices(timeoutMs: Long = LIST_TIMEOUT_MS): List<TrackerDevice> = withContext(Dispatchers.IO) {
        val deadline = monotonicMs() + timeoutMs
        val bundle = requireStoredBundle()
        listDevicesWithBundle(bundle, deadline)
    }

    suspend fun startSound(deviceId: String, timeoutMs: Long = SOUND_TIMEOUT_MS): Boolean =
        executeSoundAction(deviceId = deviceId, shouldStart = true, timeoutMs = timeoutMs)

    suspend fun stopSound(deviceId: String, timeoutMs: Long = SOUND_TIMEOUT_MS): Boolean =
        executeSoundAction(deviceId = deviceId, shouldStart = false, timeoutMs = timeoutMs)

    private suspend fun executeSoundAction(
        deviceId: String,
        shouldStart: Boolean,
        timeoutMs: Long,
    ): Boolean = withContext(Dispatchers.IO) {
        val canonicId = deviceId.removePrefix("google:").trim()
        if (canonicId.isEmpty()) {
            throw FindHubFailure(FindHubFailureCode.UNSUPPORTED_DEVICE, message = "Missing tracker identifier")
        }
        val deadline = monotonicMs() + timeoutMs
        var bundle = requireStoredBundle()
        val (checkedFcm, fcmChanged) = fcmRegisterClient.checkinOrRegister(
            existing = bundle.fcmCredentials,
            timeoutMs = remainingMs(deadline, 15_000L),
        )
        if (fcmChanged) {
            bundle = bundle.copy(fcmCredentials = checkedFcm)
            credentialPersistence.save(bundle)
        }

        val requestUuid = UUID.randomUUID().toString().lowercase()
        val acks = Channel<Unit>(capacity = 4)
        var mcs: McsPushClient? = null
        try {
            // Connect MCS best-effort so optional push ack can be observed after HTTP 200.
            mcs = runCatching {
                val client = McsPushClient(
                    credentials = bundle.fcmCredentials,
                    onPayload = { rawPayload ->
                        runCatching {
                            val update = FindHubProtos.decodeDeviceUpdate(rawPayload)
                            val rawUuid = update.fcmMetadata.requestUuid.trim().lowercase()
                            val metadataIds = update.deviceMetadata.identifierInformation.effectiveDeviceIds()
                            val uuidMatch = rawUuid.isNotEmpty() &&
                                rawUuid == requestUuid &&
                                (metadataIds.isEmpty() || canonicId in metadataIds)
                            val deviceMatch = rawUuid.isEmpty() && canonicId in metadataIds
                            if (uuidMatch || deviceMatch) {
                                acks.trySend(Unit)
                            }
                        }
                    },
                    host = mcsHost,
                    port = mcsPort,
                    socketFactory = mcsSocketFactory,
                )
                client.connectAndLogin(connectTimeoutMs = min(5_000L, remainingMs(deadline, 5_000L)))
                client
            }.getOrNull()

            val admToken = gpsOAuthClient.performNovaOAuth(
                username = bundle.username,
                aasToken = bundle.aasToken,
                androidId = bundle.fcmCredentials.gcm.androidId,
                timeoutMs = remainingMs(deadline, 15_000L),
            )
            val gcmToken = bundle.fcmCredentials.fcm.registration.token
            val fmdClientUuid = UUID.randomUUID().toString()
            val payload = if (shouldStart) {
                FindHubProtos.encodeStartSoundRequest(
                    canonicId = canonicId,
                    gcmToken = gcmToken,
                    requestUuid = requestUuid,
                    fmdClientUuid = fmdClientUuid,
                )
            } else {
                FindHubProtos.encodeStopSoundRequest(
                    canonicId = canonicId,
                    gcmToken = gcmToken,
                    requestUuid = requestUuid,
                    fmdClientUuid = fmdClientUuid,
                )
            }
            novaClient.executeAction(admToken, payload, timeoutMs = remainingMs(deadline, 15_000L))

            // Never fail after HTTP 200; wait briefly (up to 3s) for optional push acknowledgement.
            if (mcs == null || mcs.isStopped) {
                return@withContext false
            }
            val waitMs = max(0L, min(SOUND_ACK_WAIT_MS, deadline - monotonicMs()))
            if (waitMs <= 0L) return@withContext false
            withTimeoutOrNull(waitMs) { acks.receive() } != null
        } catch (e: CancellationException) {
            throw e
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Throwable) {
            throw wrapFailure(e)
        } finally {
            mcs?.close()
            acks.close()
        }
    }

    suspend fun pollDevice(
        device: TrackerDevice,
        onStage: (String) -> Unit = {},
        timeoutMs: Long = POLL_TIMEOUT_MS,
    ): DevicePollBatch = withContext(Dispatchers.IO) {
        val deadline = monotonicMs() + timeoutMs
        var bundle = requireStoredBundle()
        var bundleDirty = false

        val discovered = listDevicesWithBundle(bundle, deadline)
        if (discovered.none { it.canonicId == device.canonicId }) {
            throw FindHubFailure(FindHubFailureCode.UNSUPPORTED_DEVICE, message = "Device not found on account")
        }

        // Refresh or verify FCM credentials before connecting MCS.
        val (checkedFcm, fcmChanged) = fcmRegisterClient.checkinOrRegister(
            existing = bundle.fcmCredentials,
            timeoutMs = remainingMs(deadline, 15_000L),
        )
        if (fcmChanged) {
            bundle = bundle.copy(fcmCredentials = checkedFcm)
            bundleDirty = true
        }

        var ownerKeyVersion: Int? = null
        var ownerKeyBytes: ByteArray? = bundle.ownerKeyHex?.takeIf { it.isNotEmpty() }?.let {
            runCatching { FindHubCrypto.hexToBytes(it) }.getOrNull()
        }

        suspend fun ensureOwnerKey(): Pair<ByteArray, Int?> {
            ownerKeyBytes?.let { return it to ownerKeyVersion }
            val (key, version) = fetchAndDecryptOwnerKey(bundle, deadline)
            ownerKeyBytes = key
            ownerKeyVersion = version
            bundle = bundle.copy(ownerKeyHex = FindHubCrypto.bytesToHex(key))
            bundleDirty = true
            return key to version
        }

        val requestUuids = ConcurrentHashMap.newKeySet<String>()
        val requestKinds = ConcurrentHashMap<String, Int>()
        val fallbackActive = AtomicBoolean(false)
        val responses = Channel<ReceivedUpdate>(capacity = 32)

        fun createMcsClient(fcm: FcmCredentialsBundle): McsPushClient = McsPushClient(
            credentials = fcm,
            onPayload = { rawPayload ->
                runCatching {
                    val update = FindHubProtos.decodeDeviceUpdate(rawPayload)
                    val rawUuid = update.fcmMetadata.requestUuid.trim().lowercase()
                    if (rawUuid.isNotEmpty() && rawUuid !in requestUuids) {
                        return@runCatching
                    }
                    val metadataIds = update.deviceMetadata.identifierInformation.effectiveDeviceIds()
                    if (metadataIds.isNotEmpty() && device.canonicId !in metadataIds) {
                        return@runCatching
                    }
                    val matchedUuid: String?
                    if (rawUuid.isNotEmpty()) {
                        matchedUuid = rawUuid
                    } else {
                        if (device.canonicId !in metadataIds) return@runCatching
                        // Ignore delayed empty-UUID replies while fallback is active so an old
                        // trail reply cannot be misattributed to FMDN_HIGH_TRAFFIC.
                        if (fallbackActive.get() || requestUuids.size != 1) return@runCatching
                        matchedUuid = requestUuids.firstOrNull()
                    }
                    onStage("push-received")
                    responses.trySend(ReceivedUpdate(matchedUuid, update, rawPayload))
                }
            },
            host = mcsHost,
            port = mcsPort,
            socketFactory = mcsSocketFactory,
        )

        var mcs: McsPushClient? = null
        var reregisteredOnce = false
        try {
            onStage("fcm-connecting")
            mcs = createMcsClient(bundle.fcmCredentials)
            mcs.connectAndLogin(connectTimeoutMs = remainingMs(deadline, 10_000L))

            suspend fun sendLocate(contributorType: Int, stage: String): String {
                val requestUuid = UUID.randomUUID().toString().lowercase()
                requestUuids.add(requestUuid)
                requestKinds[requestUuid] = contributorType
                val admToken = gpsOAuthClient.performNovaOAuth(
                    username = bundle.username,
                    aasToken = bundle.aasToken,
                    androidId = bundle.fcmCredentials.gcm.androidId,
                    timeoutMs = remainingMs(deadline, 15_000L),
                )
                val payload = FindHubProtos.encodeExecuteLocateActionRequest(
                    canonicId = device.canonicId,
                    gcmRegistrationId = bundle.fcmCredentials.fcm.registration.token,
                    requestUuid = requestUuid,
                    fmdClientUuid = UUID.randomUUID().toString(),
                    contributorType = contributorType,
                )
                onStage(stage)
                novaClient.executeAction(admToken, payload, timeoutMs = remainingMs(deadline, 15_000L))
                return requestUuid
            }

            suspend fun awaitResponse(targetUuid: String, budgetMs: Long): ReceivedUpdate {
                val waitLimit = monotonicMs() + max(0L, min(budgetMs, remainingMs(deadline, budgetMs)))
                while (true) {
                    val left = waitLimit - monotonicMs()
                    if (left <= 0L) {
                        throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "Timed out waiting for location push")
                    }
                    if (mcs?.isStopped == true) {
                        throw FindHubFailure(FindHubFailureCode.NETWORK_UNAVAILABLE, message = "Push connection dropped")
                    }
                    val step = min(250L, left)
                    val received = withTimeoutOrNull(step) { responses.receive() } ?: continue
                    if (received.requestUuid == targetUuid || received.requestUuid == null) {
                        return received
                    }
                }
            }

            suspend fun reregisterAndReconnect() {
                if (reregisteredOnce) {
                    throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "Push retry exhausted")
                }
                if (deadline - monotonicMs() < MIN_REREGISTER_BUDGET_MS) {
                    throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "Insufficient budget for push reregistration")
                }
                reregisteredOnce = true
                onStage("reregistering-fcm")
                mcs?.close()
                val freshFcm = fcmRegisterClient.registerFresh(timeoutMs = remainingMs(deadline, 15_000L))
                bundle = bundle.copy(fcmCredentials = freshFcm)
                bundleDirty = true
                val replacement = createMcsClient(freshFcm)
                mcs = replacement
                replacement.connectAndLogin(connectTimeoutMs = remainingMs(deadline, 10_000L))
            }

            // 1) Request full location history trail (FMDN_ALL_LOCATIONS).
            val trailBudget = max(0L, min(TRAIL_WAIT_BUDGET_MS, ((deadline - monotonicMs()) * 0.5).toLong()))
            val trailUuid = sendLocate(FindHubProtos.FMDN_ALL_LOCATIONS, "trail-requested")
            var trailResult: NormalizedUpdateResult? = null
            var trailDecryptionError: FindHubFailure? = null

            try {
                val received = awaitResponse(trailUuid, trailBudget)
                onStage("decrypting")
                val (key, ver) = ensureOwnerKey()
                trailResult = normalizeUpdate(
                    update = received.update,
                    rawUpdate = received.rawBytes,
                    deviceId = device.id,
                    ownerKey = key,
                    ownerKeyVersion = ver,
                    ingestedAtMs = nowWallMs(),
                )
            } catch (e: FindHubFailure) {
                when (e.code) {
                    FindHubFailureCode.DECRYPTION_ERROR -> trailDecryptionError = e
                    FindHubFailureCode.TIMEOUT, FindHubFailureCode.NETWORK_UNAVAILABLE -> Unit
                    else -> throw e
                }
            }

            if (trailResult != null && trailResult.sightings.isNotEmpty()) {
                if (bundleDirty) credentialPersistence.save(bundle)
                return@withContext DevicePollBatch(trailResult.sightings, trailResult.rejectedCount)
            }

            val emptyTrail = trailResult != null &&
                trailResult.sightings.isEmpty() &&
                trailResult.rejectedCount == 0

            // 2) Fallback to current location (FMDN_HIGH_TRAFFIC), ignoring delayed empty-UUID replies.
            fallbackActive.set(true)
            val finalUpdate: ReceivedUpdate = try {
                if (mcs?.isStopped == true) {
                    reregisterAndReconnect()
                }
                val currentBudget = max(0L, min(CURRENT_WAIT_BUDGET_MS, deadline - monotonicMs()))
                val currentUuid = sendLocate(FindHubProtos.FMDN_HIGH_TRAFFIC, "current-requested")
                try {
                    awaitResponse(currentUuid, currentBudget)
                } catch (e: FindHubFailure) {
                    if (e.code != FindHubFailureCode.TIMEOUT && e.code != FindHubFailureCode.NETWORK_UNAVAILABLE) {
                        throw e
                    }
                    if (!reregisteredOnce && deadline - monotonicMs() >= MIN_REREGISTER_BUDGET_MS) {
                        reregisterAndReconnect()
                        val retryBudget = max(0L, min(CURRENT_WAIT_BUDGET_MS, deadline - monotonicMs()))
                        val retryUuid = sendLocate(FindHubProtos.FMDN_HIGH_TRAFFIC, "current-requested")
                        awaitResponse(retryUuid, retryBudget)
                    } else {
                        throw e
                    }
                }
            } catch (e: FindHubFailure) {
                if (e.code == FindHubFailureCode.TIMEOUT || e.code == FindHubFailureCode.NETWORK_UNAVAILABLE) {
                    if (emptyTrail && trailResult != null) {
                        if (bundleDirty) credentialPersistence.save(bundle)
                        return@withContext DevicePollBatch(trailResult.sightings, trailResult.rejectedCount)
                    }
                    if (trailDecryptionError != null) {
                        throw trailDecryptionError
                    }
                }
                throw e
            }

            onStage("decrypting")
            val (key, ver) = ensureOwnerKey()
            val normalized = normalizeUpdate(
                update = finalUpdate.update,
                rawUpdate = finalUpdate.rawBytes,
                deviceId = device.id,
                ownerKey = key,
                ownerKeyVersion = ver,
                ingestedAtMs = nowWallMs(),
            )
            if (bundleDirty) {
                credentialPersistence.save(bundle)
            }
            DevicePollBatch(normalized.sightings, normalized.rejectedCount)
        } catch (e: CancellationException) {
            throw e
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Throwable) {
            throw wrapFailure(e)
        } finally {
            mcs?.close()
            responses.close()
        }
    }

    private fun listDevicesWithBundle(
        bundle: FindHubCredentialBundle,
        deadlineMs: Long,
    ): List<TrackerDevice> {
        val admToken = gpsOAuthClient.performNovaOAuth(
            username = bundle.username,
            aasToken = bundle.aasToken,
            androidId = bundle.fcmCredentials.gcm.androidId,
            timeoutMs = remainingMs(deadlineMs, 15_000L),
        )
        val metadataList = novaClient.listDevices(admToken, timeoutMs = remainingMs(deadlineMs, 15_000L))
        val seen = mutableSetOf<String>()
        val result = mutableListOf<TrackerDevice>()
        for (metadata in metadataList) {
            if (metadata.identifierInformation.type != FindHubProtos.IDENTIFIER_SPOT) continue
            for (canonicId in metadata.identifierInformation.effectiveDeviceIds()) {
                if (canonicId.isNotEmpty() && seen.add(canonicId)) {
                    result.add(
                        TrackerDevice(
                            id = "google:$canonicId",
                            profileId = LIVE_PROFILE_ID,
                            canonicId = canonicId,
                            name = metadata.userDefinedDeviceName.ifBlank { "Find Hub Tracker" },
                            network = "Google Find Hub",
                        ),
                    )
                }
            }
        }
        return result
    }

    private fun fetchAndDecryptOwnerKey(
        bundle: FindHubCredentialBundle,
        deadlineMs: Long,
    ): Pair<ByteArray, Int?> {
        val sharedHex = bundle.sharedKeyHex
        if (sharedHex.isNullOrEmpty()) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Missing shared key for owner key decryption")
        }
        val sharedKey = try {
            FindHubCrypto.hexToBytes(sharedHex)
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Invalid shared key format", cause = e)
        }
        val spotToken = gpsOAuthClient.performSpotOAuth(
            username = bundle.username,
            aasToken = bundle.aasToken,
            androidId = bundle.fcmCredentials.gcm.androidId,
            timeoutMs = remainingMs(deadlineMs, 15_000L),
        )
        val eidResponse = spotClient.getEidInfo(
            spotBearerToken = spotToken,
            ownerKeyVersion = -1,
            hasOwnerKeyVersion = true,
            timeoutMs = remainingMs(deadlineMs, 15_000L),
        )
        val meta = eidResponse.encryptedOwnerKeyAndMetadata
            ?: throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Missing owner key metadata")
        val ownerKey = FindHubCrypto.decryptOwnerKey(sharedKey, meta.encryptedOwnerKey)
        val version = if (meta.hasOwnerKeyVersion) meta.ownerKeyVersion else null
        return ownerKey to version
    }

    private fun requireStoredBundle(): FindHubCredentialBundle {
        val bundle = credentialPersistence.load()
            ?: throw FindHubFailure(FindHubFailureCode.AUTHENTICATION_REQUIRED, message = "No stored Find Hub credentials")
        return SecretsJsonImporter.validate(bundle)
    }

    private fun remainingMs(deadlineMs: Long, capMs: Long): Long {
        val left = deadlineMs - monotonicMs()
        if (left <= 0L) {
            throw FindHubFailure(FindHubFailureCode.TIMEOUT, message = "Operation deadline exceeded")
        }
        return min(left, capMs)
    }

    private fun wrapFailure(error: Throwable): FindHubFailure =
        error as? FindHubFailure
            ?: FindHubFailure(FindHubFailureCode.INTERNAL_ERROR, message = error.message, cause = error)

    private data class ReceivedUpdate(
        val requestUuid: String?,
        val update: FindHubProtos.DeviceUpdate,
        val rawBytes: ByteArray,
    )

    companion object {
        const val LIVE_PROFILE_ID = "google-live"
        const val SOURCE_GOOGLE_FIND_MY = "google-find-my"
        const val AUTH_TIMEOUT_MS = 60_000L
        const val LIST_TIMEOUT_MS = 30_000L
        const val POLL_TIMEOUT_MS = 45_000L
        const val SOUND_TIMEOUT_MS = 25_000L
        private const val SOUND_ACK_WAIT_MS = 3_000L
        private const val TRAIL_WAIT_BUDGET_MS = 15_000L
        private const val CURRENT_WAIT_BUDGET_MS = 8_000L
        private const val MIN_REREGISTER_BUDGET_MS = 5_000L

        /**
         * Extracts raw wire presence of `accuracy` (field 3 inside field 10 GeoLocation)
         * along path `3 -> 4 -> 2 -> 3 -> 4 -> (5 repeated | 1) -> 10 -> 3`.
         */
        internal fun extractGeoAccuracyPresence(rawUpdate: ByteArray): Pair<List<Boolean>, Boolean> {
            if (rawUpdate.isEmpty()) return emptyList<Boolean>() to false
            val networkPresence = mutableListOf<Boolean>()
            val recentChunks = mutableListOf<ByteArray>()
            runCatching {
                ProtoWire.readFields(rawUpdate) { f1, w1 ->
                    if (f1 == 3 && w1 == ProtoWire.WIRE_BYTES) {
                        ProtoWire.readFields(readBytes()) { f2, w2 ->
                            if (f2 == 4 && w2 == ProtoWire.WIRE_BYTES) {
                                ProtoWire.readFields(readBytes()) { f3, w3 ->
                                    if (f3 == 2 && w3 == ProtoWire.WIRE_BYTES) {
                                        ProtoWire.readFields(readBytes()) { f4, w4 ->
                                            if (f4 == 3 && w4 == ProtoWire.WIRE_BYTES) {
                                                ProtoWire.readFields(readBytes()) { f5, w5 ->
                                                    if (f5 == 4 && w5 == ProtoWire.WIRE_BYTES) {
                                                        ProtoWire.readFields(readBytes()) { f6, w6 ->
                                                            when {
                                                                f6 == 5 && w6 == ProtoWire.WIRE_BYTES -> {
                                                                    networkPresence.add(locationReportHasAccuracy(readBytes()))
                                                                }
                                                                f6 == 1 && w6 == ProtoWire.WIRE_BYTES -> {
                                                                    recentChunks.add(readBytes())
                                                                }
                                                                else -> skipField(w6)
                                                            }
                                                        }
                                                    } else skipField(w5)
                                                }
                                            } else skipField(w4)
                                        }
                                    } else skipField(w3)
                                }
                            } else skipField(w2)
                        }
                    } else skipField(w1)
                }
            }
            val recentPresent = recentChunks.any(::locationReportHasAccuracy)
            return networkPresence to recentPresent
        }

        private fun locationReportHasAccuracy(reportBytes: ByteArray): Boolean {
            var found = false
            runCatching {
                ProtoWire.readFields(reportBytes) { f, w ->
                    if (f == 10 && w == ProtoWire.WIRE_BYTES) {
                        ProtoWire.readFields(readBytes()) { gf, gw ->
                            if (gf == 3) {
                                found = true
                            }
                            skipField(gw)
                        }
                    } else {
                        skipField(w)
                    }
                }
            }
            return found
        }

        internal fun normalizeUpdate(
            update: FindHubProtos.DeviceUpdate,
            rawUpdate: ByteArray?,
            deviceId: String,
            ownerKey: ByteArray,
            ownerKeyVersion: Int? = null,
            ingestedAtMs: Long = System.currentTimeMillis(),
        ): NormalizedUpdateResult {
            val registration = update.deviceMetadata.deviceRegistration
            val reports = update.deviceMetadata.reports
            val isMcu = registration.fastPairModelId == FindHubCrypto.MCU_FAST_PAIR_MODEL_ID
            val (networkAccPresence, recentAccPresence) = rawUpdate?.let(::extractGeoAccuracyPresence)
                ?: (emptyList<Boolean>() to false)

            data class Candidate(
                val report: FindHubProtos.LocationReport,
                val time: FindHubProtos.ProtoTime?,
                val rawAccuracyPresent: Boolean,
            )

            val pairs = mutableListOf<Candidate>()
            reports.networkLocations.forEachIndexed { index, report ->
                pairs.add(
                    Candidate(
                        report = report,
                        time = reports.networkLocationTimestamps.getOrNull(index),
                        rawAccuracyPresent = networkAccPresence.getOrNull(index) ?: false,
                    ),
                )
            }
            var rejected = max(0, reports.networkLocationTimestamps.size - reports.networkLocations.size)
            reports.recentLocation?.let { recent ->
                pairs.add(Candidate(recent, reports.recentLocationTimestamp, recentAccPresence))
            }

            var identityKey: ByteArray? = null
            var versionMismatch = false
            val trackerSecrets = registration.encryptedUserSecrets
            val trackerVersion = if (trackerSecrets.hasOwnerKeyVersion) trackerSecrets.ownerKeyVersion else null
            val sightings = mutableListOf<Sighting>()

            for (candidate in pairs) {
                try {
                    val time = candidate.time
                    val providerTsMs: Long?
                    val provenance: String
                    if (time != null && (time.seconds != 0L || time.nanos != 0L)) {
                        if (time.nanos < 0L || time.nanos >= 1_000_000_000L || time.seconds < 0L) {
                            throw IllegalArgumentException("Invalid provider timestamp")
                        }
                        providerTsMs = time.seconds * 1_000L + time.nanos / 1_000_000L
                        provenance = "provider"
                    } else {
                        providerTsMs = null
                        provenance = "unknown"
                    }

                    val report = candidate.report
                    if (report.status == FindHubProtos.STATUS_SEMANTIC && report.semanticLocation != null) {
                        val label = report.semanticLocation.locationName
                        if (label.isBlank()) throw IllegalArgumentException("Empty semantic label")
                        val sighting = Sighting(
                            deviceId = deviceId,
                            kind = SightingKind.SEMANTIC,
                            providerTimestampMs = providerTsMs,
                            timestampProvenance = provenance,
                            ingestedAtMs = ingestedAtMs,
                            semanticLabel = label,
                            source = SOURCE_GOOGLE_FIND_MY,
                        )
                        sighting.validate()
                        sightings.add(sighting)
                    } else {
                        val geo = report.geoLocation ?: throw IllegalArgumentException("Missing geoLocation")
                        if (
                            report.status != FindHubProtos.STATUS_LAST_KNOWN &&
                            report.status != FindHubProtos.STATUS_CROWDSOURCED &&
                            report.status != FindHubProtos.STATUS_AGGREGATED
                        ) {
                            throw IllegalArgumentException("Unsupported location status: ${report.status}")
                        }
                        val eik = identityKey ?: try {
                            FindHubCrypto.decryptIdentityKey(
                                ownerKey = ownerKey,
                                encryptedEik = trackerSecrets.encryptedIdentityKey,
                                isMcu = isMcu,
                            ).also { identityKey = it }
                        } catch (e: Exception) {
                            if (ownerKeyVersion != null && trackerVersion != null && trackerVersion != ownerKeyVersion) {
                                versionMismatch = true
                            }
                            throw e
                        }
                        val encrypted = geo.encryptedReport
                        if (encrypted.encryptedLocation.isEmpty()) {
                            throw IllegalArgumentException("Missing encryptedLocation")
                        }
                        val plaintext = if (encrypted.publicKeyRandom.isNotEmpty()) {
                            if (encrypted.publicKeyRandom.size != 20) {
                                throw IllegalArgumentException("Invalid publicKeyRandom length")
                            }
                            FindHubCrypto.decryptForeignReport(
                                identityKey = eik,
                                deviceTimeOffset = if (isMcu) 0L else geo.deviceTimeOffset,
                                publicKeyRandom = encrypted.publicKeyRandom,
                                encryptedLocation = encrypted.encryptedLocation,
                                isMcu = isMcu,
                            )
                        } else {
                            FindHubCrypto.decryptOwnReport(eik, encrypted.encryptedLocation)
                        }
                        val decoded = FindHubProtos.decodeLocation(plaintext)
                        val lat = decoded.latitude
                        val lon = decoded.longitude
                        val accuracyPresent = geo.hasAccuracy || candidate.rawAccuracyPresent
                        val accuracyValue: Double? = if (accuracyPresent) {
                            val v = geo.accuracy.toDouble()
                            if (!v.isFinite() || v < 0.0) throw IllegalArgumentException("Invalid accuracy")
                            v
                        } else {
                            null
                        }
                        val altitudeValue: Double? = if (decoded.hasAltitude) decoded.altitude.toDouble() else null
                        val sighting = Sighting(
                            deviceId = deviceId,
                            kind = SightingKind.GEOGRAPHIC,
                            latitude = lat,
                            longitude = lon,
                            altitude = altitudeValue,
                            accuracy = accuracyValue,
                            providerTimestampMs = providerTsMs,
                            timestampProvenance = provenance,
                            ingestedAtMs = ingestedAtMs,
                            source = SOURCE_GOOGLE_FIND_MY,
                        )
                        sighting.validate()
                        sightings.add(sighting)
                    }
                } catch (_: Exception) {
                    rejected += 1
                }
            }

            if (pairs.isNotEmpty() && sightings.isEmpty() && rejected > 0) {
                throw FindHubFailure(
                    FindHubFailureCode.DECRYPTION_ERROR,
                    message = if (versionMismatch) "owner-key-version-mismatch" else "Failed to decrypt tracker locations",
                )
            }
            return NormalizedUpdateResult(sightings, rejected, versionMismatch)
        }
    }
}
