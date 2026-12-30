package com.tagtrail.findhub

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonPrimitive

/**
 * Accepts JSON string or integer primitive (no booleans/floats) and emits a canonical string.
 * Supports both signed positive `int64` and unsigned `fixed64` decimal representations.
 */
object FlexibleIdStringSerializer : KSerializer<String> {
    override val descriptor: SerialDescriptor =
        PrimitiveSerialDescriptor("FlexibleIdString", PrimitiveKind.STRING)

    override fun deserialize(decoder: Decoder): String {
        val jsonDecoder = decoder as? JsonDecoder ?: return decoder.decodeString()
        val element = jsonDecoder.decodeJsonElement()
        val primitive = element as? JsonPrimitive
            ?: throw SerializationException("Expected string or integer for id field")
        val content = primitive.content
        if (!primitive.isString) {
            if (content == "true" || content == "false" || '.' in content || 'e' in content || 'E' in content) {
                throw SerializationException("Expected integer or string for id field")
            }
        }
        return content
    }

    override fun serialize(encoder: Encoder, value: String) {
        encoder.encodeString(value)
    }
}

@Serializable
data class GcmCredentials(
    @Serializable(with = FlexibleIdStringSerializer::class)
    @SerialName("android_id") val androidId: String,
    @Serializable(with = FlexibleIdStringSerializer::class)
    @SerialName("security_token") val securityToken: String,
    @SerialName("app_id") val appId: String,
    val token: String,
)

@Serializable
data class FcmInstallation(
    val token: String,
    @SerialName("refresh_token") val refreshToken: String,
    val fid: String = "",
    @SerialName("expires_in") val expiresIn: Long = 0L,
    @SerialName("created_at") val createdAt: Double? = null,
)

@Serializable
data class FcmRegistration(
    val token: String,
    val name: String = "",
)

@Serializable
data class FcmState(
    val installation: FcmInstallation,
    val registration: FcmRegistration,
)

@Serializable
data class WebPushKeys(
    val public: String,
    val private: String,
    val secret: String,
)

@Serializable
data class FcmBundleConfig(
    @SerialName("bundle_id") val bundleId: String = "",
    @SerialName("project_id") val projectId: String = "",
    @SerialName("vapid_key") val vapidKey: String? = null,
)

@Serializable
data class FcmCredentialsBundle(
    val gcm: GcmCredentials,
    val fcm: FcmState,
    val keys: WebPushKeys,
    val config: FcmBundleConfig? = null,
)

@Serializable
data class FindHubCredentialBundle(
    val username: String,
    @SerialName("aas_token") val aasToken: String,
    @SerialName("fcm_credentials") val fcmCredentials: FcmCredentialsBundle,
    @SerialName("shared_key") val sharedKeyHex: String? = null,
    @SerialName("owner_key") val ownerKeyHex: String? = null,
)
