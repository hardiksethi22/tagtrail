package com.tagtrail.findhub

/**
 * Exact protobuf codecs matching `vendor/GoogleFindMyTools`:
 * - `ProtoDecoders/Common.proto`
 * - `ProtoDecoders/DeviceUpdate.proto`
 * - `Auth/firebase_messaging/proto/android_checkin.proto`
 * - `Auth/firebase_messaging/proto/checkin.proto`
 * - `Auth/firebase_messaging/proto/mcs.proto`
 */
object FindHubProtos {
    // DeviceType
    const val DEVICE_TYPE_UNKNOWN = 0
    const val DEVICE_TYPE_ANDROID = 1
    const val DEVICE_TYPE_SPOT = 2

    // IdentifierInformationType
    const val IDENTIFIER_UNKNOWN = 0
    const val IDENTIFIER_ANDROID = 1
    const val IDENTIFIER_SPOT = 2

    // SpotContributorType
    const val FMDN_HIGH_TRAFFIC = 1
    const val FMDN_ALL_LOCATIONS = 2

    // DeviceComponent
    const val DEVICE_COMPONENT_UNSPECIFIED = 0

    // ExecuteActionType field numbers
    const val ACTION_LOCATE_TRACKER = 30
    const val ACTION_START_SOUND = 31
    const val ACTION_STOP_SOUND = 32

    // Location Status
    const val STATUS_SEMANTIC = 0
    const val STATUS_LAST_KNOWN = 1
    const val STATUS_CROWDSOURCED = 2
    const val STATUS_AGGREGATED = 3

    // Reference timestamp used by upstream GoogleFindMyTools and TagTrail worker.
    const val DEFAULT_HIGH_TRAFFIC_ENABLING_SECONDS = 1_732_120_060L

    // ChromeBuildProto / AndroidCheckinProto
    const val CHROME_PLATFORM_LINUX = 3
    const val CHROME_CHANNEL_STABLE = 1
    const val DEVICE_CHROME_BROWSER = 3

    // MCS tags
    const val MCS_HEARTBEAT_PING = 0
    const val MCS_HEARTBEAT_ACK = 1
    const val MCS_LOGIN_REQUEST = 2
    const val MCS_LOGIN_RESPONSE = 3
    const val MCS_CLOSE = 4
    const val MCS_IQ_STANZA = 7
    const val MCS_DATA_MESSAGE_STANZA = 8
    const val MCS_STREAM_ERROR_STANZA = 10
    const val MCS_SELECTIVE_ACK_EXTENSION_ID = 12
    const val MCS_STREAM_ACK_EXTENSION_ID = 13

    // ---- Common & DeviceUpdate models ----

    data class ProtoTime(val seconds: Long = 0L, val nanos: Long = 0L)

    data class SemanticLocation(val locationName: String = "")

    data class EncryptedReport(
        val publicKeyRandom: ByteArray = ByteArray(0),
        val encryptedLocation: ByteArray = ByteArray(0),
        val isOwnReport: Boolean = false,
    )

    data class GeoLocation(
        val encryptedReport: EncryptedReport = EncryptedReport(),
        val deviceTimeOffset: Long = 0L,
        val accuracy: Float = 0f,
        val hasAccuracy: Boolean = false,
    )

    data class LocationReport(
        val semanticLocation: SemanticLocation? = null,
        val geoLocation: GeoLocation? = null,
        val status: Int = STATUS_SEMANTIC,
    )

    data class DecodedLocation(
        val latitudeE7: Int = 0,
        val longitudeE7: Int = 0,
        val altitude: Int = 0,
        val hasAltitude: Boolean = false,
    ) {
        val latitude: Double get() = latitudeE7 / 1e7
        val longitude: Double get() = longitudeE7 / 1e7
    }

    data class EncryptedOwnerKeyAndMetadata(
        val encryptedOwnerKey: ByteArray = ByteArray(0),
        val ownerKeyVersion: Int = 0,
        val securityDomain: String = "",
        val hasOwnerKeyVersion: Boolean = false,
    )

    data class GetEidInfoResponse(
        val encryptedOwnerKeyAndMetadata: EncryptedOwnerKeyAndMetadata? = null,
    )

    data class IdentifierInformation(
        val phoneCanonicIds: List<String> = emptyList(),
        val type: Int = IDENTIFIER_UNKNOWN,
        val canonicIds: List<String> = emptyList(),
    ) {
        fun effectiveDeviceIds(): List<String> =
            if (type == IDENTIFIER_ANDROID) phoneCanonicIds else canonicIds
    }

    data class EncryptedUserSecrets(
        val encryptedIdentityKey: ByteArray = ByteArray(0),
        val ownerKeyVersion: Int = 0,
        val encryptedAccountKey: ByteArray = ByteArray(0),
        val hasOwnerKeyVersion: Boolean = false,
    )

    data class DeviceRegistration(
        val encryptedUserSecrets: EncryptedUserSecrets = EncryptedUserSecrets(),
        val manufacturer: String = "",
        val fastPairModelId: String = "",
        val pairDate: Int = 0,
        val model: String = "",
    )

    data class RecentLocationAndNetworkLocations(
        val recentLocation: LocationReport? = null,
        val recentLocationTimestamp: ProtoTime? = null,
        val networkLocations: List<LocationReport> = emptyList(),
        val networkLocationTimestamps: List<ProtoTime> = emptyList(),
        val minLocationsNeededForAggregation: Long = 0L,
    )

    data class DeviceMetadata(
        val identifierInformation: IdentifierInformation = IdentifierInformation(),
        val deviceRegistration: DeviceRegistration = DeviceRegistration(),
        val reports: RecentLocationAndNetworkLocations = RecentLocationAndNetworkLocations(),
        val userDefinedDeviceName: String = "",
    )

    data class ExecuteActionRequestMetadata(
        val type: Int = DEVICE_TYPE_UNKNOWN,
        val requestUuid: String = "",
        val fmdClientUuid: String = "",
        val gcmRegistrationId: String = "",
        val unknown: Boolean = false,
    )

    data class DeviceUpdate(
        val fcmMetadata: ExecuteActionRequestMetadata = ExecuteActionRequestMetadata(),
        val deviceMetadata: DeviceMetadata = DeviceMetadata(),
        val responseTime: ProtoTime? = null,
    )

    // ---- Checkin models ----

    data class AndroidCheckinResponse(
        val statsOk: Boolean = false,
        val timeMsec: Long = 0L,
        val androidId: Long = 0L,
        val securityToken: Long = 0L,
        val versionInfo: String = "",
    )

    // ---- MCS models ----

    data class McsSetting(val name: String, val value: String)
    data class McsAppData(val key: String, val value: String)
    data class McsErrorInfo(val code: Int = 0, val message: String = "", val type: String = "")
    data class McsExtension(val id: Int = 0, val data: ByteArray = ByteArray(0))

    sealed class McsMessage {
        data class HeartbeatPing(
            val streamId: Int? = null,
            val lastStreamIdReceived: Int? = null,
            val status: Long? = null,
        ) : McsMessage()

        data class HeartbeatAck(
            val streamId: Int? = null,
            val lastStreamIdReceived: Int? = null,
            val status: Long? = null,
        ) : McsMessage()

        data class LoginResponse(
            val id: String = "",
            val jid: String = "",
            val error: McsErrorInfo? = null,
            val streamId: Int? = null,
            val lastStreamIdReceived: Int? = null,
            val serverTimestamp: Long? = null,
        ) : McsMessage()

        data object Close : McsMessage()

        data class IqStanza(
            val rmqId: Long? = null,
            val type: Int = 0,
            val id: String = "",
            val extension: McsExtension? = null,
            val persistentId: String = "",
            val streamId: Int? = null,
            val lastStreamIdReceived: Int? = null,
        ) : McsMessage()

        data class DataMessageStanza(
            val id: String = "",
            val from: String = "",
            val category: String = "",
            val token: String = "",
            val appData: List<McsAppData> = emptyList(),
            val persistentId: String = "",
            val streamId: Int? = null,
            val lastStreamIdReceived: Int? = null,
            val status: Long? = null,
            val rawData: ByteArray = ByteArray(0),
        ) : McsMessage() {
            fun appDataValue(key: String): String? = appData.firstOrNull { it.key == key }?.value
        }

        data class StreamErrorStanza(val type: String = "", val text: String = "") : McsMessage()
    }

    // ---- Encoders ----

    fun encodeDevicesListRequest(requestId: String, deviceType: Int = DEVICE_TYPE_SPOT): ByteArray =
        ProtoWire.encode {
            writeMessage(1, writeEmpty = true) {
                writeEnum(1, deviceType)
                writeString(3, requestId)
            }
        }

    fun encodeExecuteLocateActionRequest(
        canonicId: String,
        gcmRegistrationId: String,
        requestUuid: String,
        fmdClientUuid: String,
        contributorType: Int,
        lastHighTrafficEnablingSeconds: Long = DEFAULT_HIGH_TRAFFIC_ENABLING_SECONDS,
    ): ByteArray = ProtoWire.encode {
        // scope = 1
        writeMessage(1, writeEmpty = true) {
            writeEnum(2, DEVICE_TYPE_SPOT)
            writeMessage(3, writeEmpty = true) {
                writeMessage(1, writeEmpty = true) {
                    writeString(1, canonicId)
                }
            }
        }
        // action = 2
        writeMessage(2, writeEmpty = true) {
            writeMessage(ACTION_LOCATE_TRACKER, writeEmpty = true) {
                writeMessage(2, writeEmpty = true) {
                    writeUInt32(1, lastHighTrafficEnablingSeconds)
                }
                writeEnum(3, contributorType)
            }
        }
        // requestMetadata = 3
        writeMessage(3, writeEmpty = true) {
            writeEnum(1, DEVICE_TYPE_SPOT)
            writeString(2, requestUuid)
            writeString(3, fmdClientUuid)
            writeMessage(4, writeEmpty = true) {
                writeString(1, gcmRegistrationId)
            }
            writeBool(6, true)
        }
    }

    fun encodeStartSoundRequest(
        canonicId: String,
        gcmToken: String,
        requestUuid: String,
        fmdClientUuid: String,
    ): ByteArray = encodeSoundActionRequest(
        canonicId = canonicId,
        gcmToken = gcmToken,
        requestUuid = requestUuid,
        fmdClientUuid = fmdClientUuid,
        actionField = ACTION_START_SOUND,
    )

    fun encodeStopSoundRequest(
        canonicId: String,
        gcmToken: String,
        requestUuid: String,
        fmdClientUuid: String,
    ): ByteArray = encodeSoundActionRequest(
        canonicId = canonicId,
        gcmToken = gcmToken,
        requestUuid = requestUuid,
        fmdClientUuid = fmdClientUuid,
        actionField = ACTION_STOP_SOUND,
    )

    private fun encodeSoundActionRequest(
        canonicId: String,
        gcmToken: String,
        requestUuid: String,
        fmdClientUuid: String,
        actionField: Int,
    ): ByteArray = ProtoWire.encode {
        // scope = 1
        writeMessage(1, writeEmpty = true) {
            writeEnum(2, DEVICE_TYPE_SPOT)
            writeMessage(3, writeEmpty = true) {
                writeMessage(1, writeEmpty = true) {
                    writeString(1, canonicId)
                }
            }
        }
        // action = 2 (startSound = 31, stopSound = 32, component = DEVICE_COMPONENT_UNSPECIFIED (0))
        writeMessage(2, writeEmpty = true) {
            writeMessage(actionField, writeEmpty = true) {
                writeEnum(1, DEVICE_COMPONENT_UNSPECIFIED)
            }
        }
        // requestMetadata = 3
        writeMessage(3, writeEmpty = true) {
            writeEnum(1, DEVICE_TYPE_SPOT)
            writeString(2, requestUuid)
            writeString(3, fmdClientUuid)
            writeMessage(4, writeEmpty = true) {
                writeString(1, gcmToken)
            }
            writeBool(6, true)
        }
    }

    fun encodeGetEidInfoRequest(
        ownerKeyVersion: Int = -1,
        hasOwnerKeyVersion: Boolean = true,
    ): ByteArray = ProtoWire.encode {
        writeInt32(1, ownerKeyVersion)
        writeBool(2, hasOwnerKeyVersion)
    }

    fun encodeEncryptionUnlockRequestExtras(
        sessionId: String,
        securityDomainName: String = "finder_hw",
        operation: Int = 1,
        unknown: Int = 0,
    ): ByteArray = ProtoWire.encode {
        writeInt32(1, operation)
        writeMessage(2, writeEmpty = true) {
            writeString(1, securityDomainName)
            writeInt32(2, unknown)
        }
        writeString(6, sessionId)
    }

    fun encodeLocation(
        latitudeE7: Int,
        longitudeE7: Int,
        altitude: Int? = null,
    ): ByteArray = ProtoWire.encode {
        writeSFixed32(1, latitudeE7)
        writeSFixed32(2, longitudeE7)
        if (altitude != null) writeInt32(3, altitude, writeZero = true)
    }

    fun encodeAndroidCheckinRequest(
        chromeVersion: String = "94.0.4606.51",
        androidId: Long? = null,
        securityToken: Long? = null,
    ): ByteArray = ProtoWire.encode {
        if (androidId != null && securityToken != null && androidId != 0L && securityToken != 0L) {
            writeInt64(2, androidId, writeZero = true)
            writeFixed64(13, securityToken, writeZero = true)
        }
        writeMessage(4, writeEmpty = true) {
            writeEnum(12, DEVICE_CHROME_BROWSER, writeZero = true)
            writeMessage(13, writeEmpty = true) {
                writeEnum(1, CHROME_PLATFORM_LINUX, writeZero = true)
                writeString(2, chromeVersion, writeEmpty = true)
                writeEnum(3, CHROME_CHANNEL_STABLE, writeZero = true)
            }
        }
        writeInt32(14, 3, writeZero = true)
        writeInt32(22, 0, writeZero = true)
    }

    fun encodeLoginRequest(
        androidIdDecimal: String,
        securityTokenDecimal: String,
        chromeVersion: String = "94.0.4606.51",
        receivedPersistentIds: List<String> = emptyList(),
        serverHeartbeatIntervalSec: Int = 10,
    ): ByteArray {
        val hexDeviceId = java.lang.Long.toUnsignedString(
            java.lang.Long.parseUnsignedLong(androidIdDecimal),
            16,
        )
        return ProtoWire.encode {
            writeString(1, chromeVersion, writeEmpty = true)
            writeString(2, "mcs.android.com", writeEmpty = true)
            writeString(3, androidIdDecimal, writeEmpty = true)
            writeString(4, androidIdDecimal, writeEmpty = true)
            writeString(5, securityTokenDecimal, writeEmpty = true)
            writeString(6, "android-$hexDeviceId")
            writeMessage(8, writeEmpty = true) {
                writeString(1, "new_vc", writeEmpty = true)
                writeString(2, "1", writeEmpty = true)
            }
            for (pid in receivedPersistentIds) {
                writeString(10, pid)
            }
            writeBool(12, false, writeFalse = true)
            if (serverHeartbeatIntervalSec > 0) {
                writeMessage(13, writeEmpty = true) {
                    writeString(1, "", writeEmpty = true)
                    writeBool(2, true, writeFalse = true)
                    writeInt32(3, serverHeartbeatIntervalSec * 1000, writeZero = true)
                }
            }
            writeBool(14, true)
            writeEnum(16, 2) // ANDROID_ID
            writeInt32(17, 1) // network_type = 1
        }
    }

    fun encodeHeartbeatAck(lastStreamIdReceived: Int?): ByteArray = ProtoWire.encode {
        if (lastStreamIdReceived != null) writeInt32(2, lastStreamIdReceived, writeZero = true)
    }

    fun encodeHeartbeatPing(lastStreamIdReceived: Int?): ByteArray = ProtoWire.encode {
        if (lastStreamIdReceived != null) writeInt32(2, lastStreamIdReceived, writeZero = true)
    }

    fun encodeSelectiveAckIq(persistentId: String): ByteArray {
        val selectiveAckBytes = ProtoWire.encode {
            writeString(1, persistentId)
        }
        return ProtoWire.encode {
            writeEnum(2, 1, writeZero = true) // SET
            writeString(3, "", writeEmpty = true)
            writeMessage(7, writeEmpty = true) {
                writeInt32(1, MCS_SELECTIVE_ACK_EXTENSION_ID, writeZero = true)
                writeBytes(2, selectiveAckBytes, writeEmpty = true)
            }
        }
    }

    // ---- Decoders ----

    fun decodeTime(bytes: ByteArray): ProtoTime {
        var seconds = 0L
        var nanos = 0L
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_VARINT) seconds = readUInt32() else skipField(wire)
                2 -> if (wire == ProtoWire.WIRE_VARINT) nanos = readUInt32() else skipField(wire)
                else -> skipField(wire)
            }
        }
        return ProtoTime(seconds, nanos)
    }

    fun decodeLocation(bytes: ByteArray): DecodedLocation {
        var lat = 0
        var lon = 0
        var alt = 0
        var hasAlt = false
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_FIXED32) lat = readSFixed32() else skipField(wire)
                2 -> if (wire == ProtoWire.WIRE_FIXED32) lon = readSFixed32() else skipField(wire)
                3 -> if (wire == ProtoWire.WIRE_VARINT) {
                    alt = readInt32()
                    hasAlt = true
                } else skipField(wire)
                else -> skipField(wire)
            }
        }
        return DecodedLocation(lat, lon, alt, hasAlt)
    }

    fun decodeGetEidInfoResponse(bytes: ByteArray): GetEidInfoResponse {
        var metadata: EncryptedOwnerKeyAndMetadata? = null
        ProtoWire.readFields(bytes) { field, wire ->
            if (field == 4 && wire == ProtoWire.WIRE_BYTES) {
                var encOwner = ByteArray(0)
                var version = 0
                var hasVersion = false
                var domain = ""
                ProtoWire.readFields(readBytes()) { f, w ->
                    when (f) {
                        1 -> if (w == ProtoWire.WIRE_BYTES) encOwner = readBytes() else skipField(w)
                        2 -> if (w == ProtoWire.WIRE_VARINT) {
                            version = readInt32()
                            hasVersion = true
                        } else skipField(w)
                        3 -> if (w == ProtoWire.WIRE_BYTES) domain = readString() else skipField(w)
                        else -> skipField(w)
                    }
                }
                metadata = EncryptedOwnerKeyAndMetadata(encOwner, version, domain, hasVersion)
            } else {
                skipField(wire)
            }
        }
        return GetEidInfoResponse(metadata)
    }

    fun decodeDevicesList(bytes: ByteArray): List<DeviceMetadata> {
        val result = mutableListOf<DeviceMetadata>()
        ProtoWire.readFields(bytes) { field, wire ->
            if (field == 2 && wire == ProtoWire.WIRE_BYTES) {
                result.add(decodeDeviceMetadata(readBytes()))
            } else {
                skipField(wire)
            }
        }
        return result
    }

    fun decodeDeviceUpdate(bytes: ByteArray): DeviceUpdate {
        var fcmMeta = ExecuteActionRequestMetadata()
        var devMeta = DeviceMetadata()
        var respTime: ProtoTime? = null
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_BYTES) fcmMeta = decodeActionMetadata(readBytes()) else skipField(wire)
                2 -> if (wire == ProtoWire.WIRE_BYTES) {
                    ProtoWire.readFields(readBytes()) { f, w ->
                        if (f == 1 && w == ProtoWire.WIRE_BYTES) respTime = decodeTime(readBytes()) else skipField(w)
                    }
                } else skipField(wire)
                3 -> if (wire == ProtoWire.WIRE_BYTES) devMeta = decodeDeviceMetadata(readBytes()) else skipField(wire)
                else -> skipField(wire)
            }
        }
        return DeviceUpdate(fcmMeta, devMeta, respTime)
    }

    fun decodeActionMetadata(bytes: ByteArray): ExecuteActionRequestMetadata {
        var type = DEVICE_TYPE_UNKNOWN
        var requestUuid = ""
        var clientUuid = ""
        var gcmRegId = ""
        var unknown = false
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_VARINT) type = readInt32() else skipField(wire)
                2 -> if (wire == ProtoWire.WIRE_BYTES) requestUuid = readString() else skipField(wire)
                3 -> if (wire == ProtoWire.WIRE_BYTES) clientUuid = readString() else skipField(wire)
                4 -> if (wire == ProtoWire.WIRE_BYTES) {
                    ProtoWire.readFields(readBytes()) { f, w ->
                        if (f == 1 && w == ProtoWire.WIRE_BYTES) gcmRegId = readString() else skipField(w)
                    }
                } else skipField(wire)
                6 -> if (wire == ProtoWire.WIRE_VARINT) unknown = readBool() else skipField(wire)
                else -> skipField(wire)
            }
        }
        return ExecuteActionRequestMetadata(type, requestUuid, clientUuid, gcmRegId, unknown)
    }

    fun decodeDeviceMetadata(bytes: ByteArray): DeviceMetadata {
        var ident = IdentifierInformation()
        var reg = DeviceRegistration()
        var reports = RecentLocationAndNetworkLocations()
        var name = ""
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_BYTES) ident = decodeIdentifierInfo(readBytes()) else skipField(wire)
                4 -> if (wire == ProtoWire.WIRE_BYTES) {
                    ProtoWire.readFields(readBytes()) { f, w ->
                        when (f) {
                            1 -> if (w == ProtoWire.WIRE_BYTES) reg = decodeDeviceRegistration(readBytes()) else skipField(w)
                            2 -> if (w == ProtoWire.WIRE_BYTES) reports = decodeLocationInformation(readBytes()) else skipField(w)
                            else -> skipField(w)
                        }
                    }
                } else skipField(wire)
                5 -> if (wire == ProtoWire.WIRE_BYTES) name = readString() else skipField(wire)
                else -> skipField(wire)
            }
        }
        return DeviceMetadata(ident, reg, reports, name)
    }

    private fun decodeIdentifierInfo(bytes: ByteArray): IdentifierInformation {
        val phoneIds = mutableListOf<String>()
        var type = IDENTIFIER_UNKNOWN
        val canonicIds = mutableListOf<String>()
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_BYTES) {
                    ProtoWire.readFields(readBytes()) { f, w ->
                        if (f == 2 && w == ProtoWire.WIRE_BYTES) phoneIds.addAll(decodeCanonicIds(readBytes())) else skipField(w)
                    }
                } else skipField(wire)
                2 -> if (wire == ProtoWire.WIRE_VARINT) type = readInt32() else skipField(wire)
                3 -> if (wire == ProtoWire.WIRE_BYTES) canonicIds.addAll(decodeCanonicIds(readBytes())) else skipField(wire)
                else -> skipField(wire)
            }
        }
        return IdentifierInformation(phoneIds, type, canonicIds)
    }

    private fun decodeCanonicIds(bytes: ByteArray): List<String> {
        val ids = mutableListOf<String>()
        ProtoWire.readFields(bytes) { field, wire ->
            if (field == 1 && wire == ProtoWire.WIRE_BYTES) {
                var id = ""
                ProtoWire.readFields(readBytes()) { f, w ->
                    if (f == 1 && w == ProtoWire.WIRE_BYTES) id = readString() else skipField(w)
                }
                if (id.isNotEmpty()) ids.add(id)
            } else {
                skipField(wire)
            }
        }
        return ids
    }

    private fun decodeDeviceRegistration(bytes: ByteArray): DeviceRegistration {
        var secrets = EncryptedUserSecrets()
        var manufacturer = ""
        var fastPairModelId = ""
        var pairDate = 0
        var model = ""
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                19 -> if (wire == ProtoWire.WIRE_BYTES) secrets = decodeEncryptedUserSecrets(readBytes()) else skipField(wire)
                20 -> if (wire == ProtoWire.WIRE_BYTES) manufacturer = readString() else skipField(wire)
                21 -> if (wire == ProtoWire.WIRE_BYTES) fastPairModelId = readString() else skipField(wire)
                23 -> if (wire == ProtoWire.WIRE_VARINT) pairDate = readInt32() else skipField(wire)
                34 -> if (wire == ProtoWire.WIRE_BYTES) model = readString() else skipField(wire)
                else -> skipField(wire)
            }
        }
        return DeviceRegistration(secrets, manufacturer, fastPairModelId, pairDate, model)
    }

    private fun decodeEncryptedUserSecrets(bytes: ByteArray): EncryptedUserSecrets {
        var encEik = ByteArray(0)
        var version = 0
        var hasVersion = false
        var encAcct = ByteArray(0)
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_BYTES) encEik = readBytes() else skipField(wire)
                3 -> if (wire == ProtoWire.WIRE_VARINT) {
                    version = readInt32()
                    hasVersion = true
                } else skipField(wire)
                4 -> if (wire == ProtoWire.WIRE_BYTES) encAcct = readBytes() else skipField(wire)
                else -> skipField(wire)
            }
        }
        return EncryptedUserSecrets(encEik, version, encAcct, hasVersion)
    }

    private fun decodeLocationInformation(bytes: ByteArray): RecentLocationAndNetworkLocations {
        var result = RecentLocationAndNetworkLocations()
        ProtoWire.readFields(bytes) { field, wire ->
            if (field == 3 && wire == ProtoWire.WIRE_BYTES) {
                ProtoWire.readFields(readBytes()) { f, w ->
                    if (f == 4 && w == ProtoWire.WIRE_BYTES) {
                        result = decodeRecentAndNetwork(readBytes())
                    } else {
                        skipField(w)
                    }
                }
            } else {
                skipField(wire)
            }
        }
        return result
    }

    private fun decodeRecentAndNetwork(bytes: ByteArray): RecentLocationAndNetworkLocations {
        var recentLoc: LocationReport? = null
        var recentTime: ProtoTime? = null
        val netLocs = mutableListOf<LocationReport>()
        val netTimes = mutableListOf<ProtoTime>()
        var minNeeded = 0L
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_BYTES) recentLoc = decodeLocationReport(readBytes()) else skipField(wire)
                2 -> if (wire == ProtoWire.WIRE_BYTES) recentTime = decodeTime(readBytes()) else skipField(wire)
                5 -> if (wire == ProtoWire.WIRE_BYTES) netLocs.add(decodeLocationReport(readBytes())) else skipField(wire)
                6 -> if (wire == ProtoWire.WIRE_BYTES) netTimes.add(decodeTime(readBytes())) else skipField(wire)
                9 -> if (wire == ProtoWire.WIRE_VARINT) minNeeded = readUInt32() else skipField(wire)
                else -> skipField(wire)
            }
        }
        return RecentLocationAndNetworkLocations(recentLoc, recentTime, netLocs, netTimes, minNeeded)
    }

    private fun decodeLocationReport(bytes: ByteArray): LocationReport {
        var semantic: SemanticLocation? = null
        var geo: GeoLocation? = null
        var status = STATUS_SEMANTIC
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                5 -> if (wire == ProtoWire.WIRE_BYTES) {
                    var name = ""
                    ProtoWire.readFields(readBytes()) { f, w ->
                        if (f == 1 && w == ProtoWire.WIRE_BYTES) name = readString() else skipField(w)
                    }
                    semantic = SemanticLocation(name)
                } else skipField(wire)
                10 -> if (wire == ProtoWire.WIRE_BYTES) geo = decodeGeoLocation(readBytes()) else skipField(wire)
                11 -> if (wire == ProtoWire.WIRE_VARINT) status = readInt32() else skipField(wire)
                else -> skipField(wire)
            }
        }
        return LocationReport(semantic, geo, status)
    }

    private fun decodeGeoLocation(bytes: ByteArray): GeoLocation {
        var enc = EncryptedReport()
        var offset = 0L
        var accuracy = 0f
        var hasAccuracy = false
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_BYTES) {
                    var pubRand = ByteArray(0)
                    var encLoc = ByteArray(0)
                    var isOwn = false
                    ProtoWire.readFields(readBytes()) { f, w ->
                        when (f) {
                            1 -> if (w == ProtoWire.WIRE_BYTES) pubRand = readBytes() else skipField(w)
                            2 -> if (w == ProtoWire.WIRE_BYTES) encLoc = readBytes() else skipField(w)
                            3 -> if (w == ProtoWire.WIRE_VARINT) isOwn = readBool() else skipField(w)
                            else -> skipField(w)
                        }
                    }
                    enc = EncryptedReport(pubRand, encLoc, isOwn)
                } else skipField(wire)
                2 -> if (wire == ProtoWire.WIRE_VARINT) offset = readUInt32() else skipField(wire)
                3 -> if (wire == ProtoWire.WIRE_FIXED32) {
                    accuracy = readFloat()
                    hasAccuracy = true
                } else skipField(wire)
                else -> skipField(wire)
            }
        }
        return GeoLocation(enc, offset, accuracy, hasAccuracy)
    }

    fun decodeAndroidCheckinResponse(bytes: ByteArray): AndroidCheckinResponse {
        var statsOk = false
        var timeMsec = 0L
        var androidId = 0L
        var securityToken = 0L
        var versionInfo = ""
        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_VARINT) statsOk = readBool() else skipField(wire)
                3 -> if (wire == ProtoWire.WIRE_VARINT) timeMsec = readInt64() else skipField(wire)
                7 -> if (wire == ProtoWire.WIRE_FIXED64) androidId = readFixed64() else skipField(wire)
                8 -> if (wire == ProtoWire.WIRE_FIXED64) securityToken = readFixed64() else skipField(wire)
                11 -> if (wire == ProtoWire.WIRE_BYTES) versionInfo = readString() else skipField(wire)
                else -> skipField(wire)
            }
        }
        return AndroidCheckinResponse(statsOk, timeMsec, androidId, securityToken, versionInfo)
    }

    fun decodeMcsMessage(tag: Int, bytes: ByteArray): McsMessage? = when (tag) {
        MCS_HEARTBEAT_PING -> {
            var streamId: Int? = null
            var lastStreamId: Int? = null
            var status: Long? = null
            ProtoWire.readFields(bytes) { f, w ->
                when (f) {
                    1 -> if (w == ProtoWire.WIRE_VARINT) streamId = readInt32() else skipField(w)
                    2 -> if (w == ProtoWire.WIRE_VARINT) lastStreamId = readInt32() else skipField(w)
                    3 -> if (w == ProtoWire.WIRE_VARINT) status = readInt64() else skipField(w)
                    else -> skipField(w)
                }
            }
            McsMessage.HeartbeatPing(streamId, lastStreamId, status)
        }
        MCS_HEARTBEAT_ACK -> {
            var streamId: Int? = null
            var lastStreamId: Int? = null
            var status: Long? = null
            ProtoWire.readFields(bytes) { f, w ->
                when (f) {
                    1 -> if (w == ProtoWire.WIRE_VARINT) streamId = readInt32() else skipField(w)
                    2 -> if (w == ProtoWire.WIRE_VARINT) lastStreamId = readInt32() else skipField(w)
                    3 -> if (w == ProtoWire.WIRE_VARINT) status = readInt64() else skipField(w)
                    else -> skipField(w)
                }
            }
            McsMessage.HeartbeatAck(streamId, lastStreamId, status)
        }
        MCS_LOGIN_RESPONSE -> {
            var id = ""
            var jid = ""
            var error: McsErrorInfo? = null
            var streamId: Int? = null
            var lastStreamId: Int? = null
            var serverTs: Long? = null
            ProtoWire.readFields(bytes) { f, w ->
                when (f) {
                    1 -> if (w == ProtoWire.WIRE_BYTES) id = readString() else skipField(w)
                    2 -> if (w == ProtoWire.WIRE_BYTES) jid = readString() else skipField(w)
                    3 -> if (w == ProtoWire.WIRE_BYTES) {
                        var code = 0
                        var msg = ""
                        var type = ""
                        ProtoWire.readFields(readBytes()) { ef, ew ->
                            when (ef) {
                                1 -> if (ew == ProtoWire.WIRE_VARINT) code = readInt32() else skipField(ew)
                                2 -> if (ew == ProtoWire.WIRE_BYTES) msg = readString() else skipField(ew)
                                3 -> if (ew == ProtoWire.WIRE_BYTES) type = readString() else skipField(ew)
                                else -> skipField(ew)
                            }
                        }
                        error = McsErrorInfo(code, msg, type)
                    } else skipField(w)
                    5 -> if (w == ProtoWire.WIRE_VARINT) streamId = readInt32() else skipField(w)
                    6 -> if (w == ProtoWire.WIRE_VARINT) lastStreamId = readInt32() else skipField(w)
                    8 -> if (w == ProtoWire.WIRE_VARINT) serverTs = readInt64() else skipField(w)
                    else -> skipField(w)
                }
            }
            McsMessage.LoginResponse(id, jid, error, streamId, lastStreamId, serverTs)
        }
        MCS_CLOSE -> McsMessage.Close
        MCS_IQ_STANZA -> {
            var rmqId: Long? = null
            var type = 0
            var id = ""
            var ext: McsExtension? = null
            var persistentId = ""
            var streamId: Int? = null
            var lastStreamId: Int? = null
            ProtoWire.readFields(bytes) { f, w ->
                when (f) {
                    1 -> if (w == ProtoWire.WIRE_VARINT) rmqId = readInt64() else skipField(w)
                    2 -> if (w == ProtoWire.WIRE_VARINT) type = readInt32() else skipField(w)
                    3 -> if (w == ProtoWire.WIRE_BYTES) id = readString() else skipField(w)
                    7 -> if (w == ProtoWire.WIRE_BYTES) {
                        var eid = 0
                        var edata = ByteArray(0)
                        ProtoWire.readFields(readBytes()) { ef, ew ->
                            when (ef) {
                                1 -> if (ew == ProtoWire.WIRE_VARINT) eid = readInt32() else skipField(ew)
                                2 -> if (ew == ProtoWire.WIRE_BYTES) edata = readBytes() else skipField(ew)
                                else -> skipField(ew)
                            }
                        }
                        ext = McsExtension(eid, edata)
                    } else skipField(w)
                    8 -> if (w == ProtoWire.WIRE_BYTES) persistentId = readString() else skipField(w)
                    9 -> if (w == ProtoWire.WIRE_VARINT) streamId = readInt32() else skipField(w)
                    10 -> if (w == ProtoWire.WIRE_VARINT) lastStreamId = readInt32() else skipField(w)
                    else -> skipField(w)
                }
            }
            McsMessage.IqStanza(rmqId, type, id, ext, persistentId, streamId, lastStreamId)
        }
        MCS_DATA_MESSAGE_STANZA -> {
            var id = ""
            var from = ""
            var category = ""
            var token = ""
            val appData = mutableListOf<McsAppData>()
            var persistentId = ""
            var streamId: Int? = null
            var lastStreamId: Int? = null
            var status: Long? = null
            var rawData = ByteArray(0)
            ProtoWire.readFields(bytes) { f, w ->
                when (f) {
                    2 -> if (w == ProtoWire.WIRE_BYTES) id = readString() else skipField(w)
                    3 -> if (w == ProtoWire.WIRE_BYTES) from = readString() else skipField(w)
                    5 -> if (w == ProtoWire.WIRE_BYTES) category = readString() else skipField(w)
                    6 -> if (w == ProtoWire.WIRE_BYTES) token = readString() else skipField(w)
                    7 -> if (w == ProtoWire.WIRE_BYTES) {
                        var k = ""
                        var v = ""
                        ProtoWire.readFields(readBytes()) { af, aw ->
                            when (af) {
                                1 -> if (aw == ProtoWire.WIRE_BYTES) k = readString() else skipField(aw)
                                2 -> if (aw == ProtoWire.WIRE_BYTES) v = readString() else skipField(aw)
                                else -> skipField(aw)
                            }
                        }
                        appData.add(McsAppData(k, v))
                    } else skipField(w)
                    9 -> if (w == ProtoWire.WIRE_BYTES) persistentId = readString() else skipField(w)
                    10 -> if (w == ProtoWire.WIRE_VARINT) streamId = readInt32() else skipField(w)
                    11 -> if (w == ProtoWire.WIRE_VARINT) lastStreamId = readInt32() else skipField(w)
                    20 -> if (w == ProtoWire.WIRE_VARINT) status = readInt64() else skipField(w)
                    21 -> if (w == ProtoWire.WIRE_BYTES) rawData = readBytes() else skipField(w)
                    else -> skipField(w)
                }
            }
            McsMessage.DataMessageStanza(
                id, from, category, token, appData, persistentId, streamId, lastStreamId, status, rawData,
            )
        }
        MCS_STREAM_ERROR_STANZA -> {
            var type = ""
            var text = ""
            ProtoWire.readFields(bytes) { f, w ->
                when (f) {
                    1 -> if (w == ProtoWire.WIRE_BYTES) type = readString() else skipField(w)
                    2 -> if (w == ProtoWire.WIRE_BYTES) text = readString() else skipField(w)
                    else -> skipField(w)
                }
            }
            McsMessage.StreamErrorStanza(type, text)
        }
        else -> null
    }
}
