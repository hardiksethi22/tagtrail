package com.tagtrail.findhub

import kotlinx.serialization.json.Json
import java.security.KeyFactory
import java.security.interfaces.ECPrivateKey
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Base64

/**
 * Validates and parses imported `secrets.json` bundles produced by GoogleFindMyTools or TagTrail.
 */
object SecretsJsonImporter {
    const val MAX_BYTES = 512 * 1024
    private val STRICT_HEX = Regex("^[0-9a-fA-F]+$")
    private val VALID_AES_BYTES = setOf(16, 24, 32)
    private val json = Json { ignoreUnknownKeys = true }

    fun parse(jsonContent: String): Result<FindHubCredentialBundle> = runCatching {
        val rawBytes = jsonContent.toByteArray(Charsets.UTF_8)
        if (rawBytes.isEmpty() || rawBytes.size > MAX_BYTES) {
            throw FindHubFailure(
                FindHubFailureCode.AUTHENTICATION_REQUIRED,
                message = "Credentials file must be between 1 byte and 512 KB",
            )
        }
        val bundle = try {
            json.decodeFromString(FindHubCredentialBundle.serializer(), jsonContent)
        } catch (e: Exception) {
            throw FindHubFailure(
                FindHubFailureCode.AUTHENTICATION_REQUIRED,
                message = "Invalid credentials JSON format",
                cause = e,
            )
        }
        validate(bundle)
    }

    fun validate(bundle: FindHubCredentialBundle): FindHubCredentialBundle {
        if (bundle.username.isBlank() || bundle.aasToken.isBlank()) {
            throw invalid("Missing account username or AAS token")
        }
        val gcm = bundle.fcmCredentials.gcm
        if (FcmRegisterClient.parsePositiveUint64BitsOrNull(gcm.androidId) == null) {
            throw invalid("Invalid GCM android_id")
        }
        if (FcmRegisterClient.parsePositiveUint64BitsOrNull(gcm.securityToken) == null) {
            throw invalid("Invalid GCM security_token")
        }
        if (gcm.appId.isBlank() || gcm.token.isBlank()) {
            throw invalid("Missing GCM registration fields")
        }
        val installation = bundle.fcmCredentials.fcm.installation
        if (installation.token.isBlank() || installation.refreshToken.isBlank()) {
            throw invalid("Missing FCM installation tokens")
        }
        validateFid(installation.fid)
        if (bundle.fcmCredentials.fcm.registration.token.isBlank()) {
            throw invalid("Missing FCM registration token")
        }
        validateWebPushKeys(bundle.fcmCredentials.keys)

        val sharedHex = bundle.sharedKeyHex
        val ownerHex = bundle.ownerKeyHex
        if (sharedHex != null) {
            validateStrictHexKey(sharedHex, "shared_key")
        }
        if (ownerHex != null) {
            validateStrictHexKey(ownerHex, "owner_key")
            if (sharedHex.isNullOrEmpty()) {
                throw invalid("shared_key is required when owner_key is set")
            }
        }
        if (sharedHex == null && ownerHex == null) {
            throw invalid("Missing encryption keys (shared_key / owner_key)")
        }
        return bundle
    }

    private fun validateFid(fid: String) {
        if (fid.isBlank()) throw invalid("Missing Firebase installation ID (fid)")
        val decoded = try {
            decodeBase64Strict(fid)
        } catch (e: IllegalArgumentException) {
            throw invalid("Invalid Firebase installation ID encoding", e)
        }
        if (decoded.size != 17 || (decoded[0].toInt() and 0xF0) != 0x70) {
            throw invalid("Invalid Firebase installation ID format")
        }
    }

    private fun validateWebPushKeys(keys: WebPushKeys) {
        if (keys.public.isBlank() || keys.private.isBlank() || keys.secret.isBlank()) {
            throw invalid("Missing WebPush key material")
        }
        val privBytes = try {
            decodeBase64Strict(keys.private)
        } catch (e: IllegalArgumentException) {
            throw invalid("Invalid WebPush private key encoding", e)
        }
        val pubBytes = try {
            decodeBase64Strict(keys.public)
        } catch (e: IllegalArgumentException) {
            throw invalid("Invalid WebPush public key encoding", e)
        }
        val secretBytes = try {
            decodeBase64Strict(keys.secret)
        } catch (e: IllegalArgumentException) {
            throw invalid("Invalid WebPush auth secret encoding", e)
        }
        if (secretBytes.size != 16) {
            throw invalid("WebPush auth secret must be 16 bytes")
        }
        if (pubBytes.size != 65 || pubBytes[0] != 0x04.toByte()) {
            throw invalid("WebPush public key must be 65B uncompressed P-256")
        }
        val privateKey = try {
            KeyFactory.getInstance("EC").generatePrivate(PKCS8EncodedKeySpec(privBytes)) as? ECPrivateKey
                ?: throw invalid("WebPush private key must be EC P-256")
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Exception) {
            throw invalid("Invalid WebPush private key", e)
        }
        // Verify curve matches SECP256R1 and derived public point matches `pubBytes`.
        try {
            val pubPoint = WebPushEce.decodeP256Uncompressed(pubBytes, KeyFactory.getInstance("EC"))
            val privOrder = privateKey.params.order
            val p256Spec = pubPoint.params
            if (privOrder != p256Spec.order) {
                throw invalid("WebPush private key is not on P-256")
            }
            val derived = org.bouncycastle.crypto.ec.CustomNamedCurves.getByName("secp256r1")
                .g.multiply(privateKey.s).normalize()
            val expectedX = derived.xCoord.toBigInteger().toByteArray().let { normalize32(it) }
            val expectedY = derived.yCoord.toBigInteger().toByteArray().let { normalize32(it) }
            val actualX = pubBytes.copyOfRange(1, 33)
            val actualY = pubBytes.copyOfRange(33, 65)
            if (!expectedX.contentEquals(actualX) || !expectedY.contentEquals(actualY)) {
                throw invalid("WebPush public key does not match private key")
            }
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Exception) {
            throw invalid("WebPush key pair verification failed", e)
        }
    }

    private fun validateStrictHexKey(value: String, name: String) {
        if (value.isEmpty() || value.length % 2 != 0 || !STRICT_HEX.matches(value)) {
            throw invalid("Invalid hex format for $name")
        }
        if ((value.length / 2) !in VALID_AES_BYTES) {
            throw invalid("Invalid key length for $name")
        }
    }

    private fun decodeBase64Strict(value: String): ByteArray {
        if (value.any { it.isWhitespace() }) {
            throw IllegalArgumentException("Whitespace not permitted in base64 value")
        }
        val clean = value.trimEnd('=')
        return if ('-' in clean || '_' in clean) {
            Base64.getUrlDecoder().decode(clean)
        } else {
            Base64.getDecoder().decode(clean)
        }
    }

    private fun normalize32(raw: ByteArray): ByteArray = when {
        raw.size == 32 -> raw
        raw.size == 33 && raw[0] == 0.toByte() -> raw.copyOfRange(1, 33)
        raw.size < 32 -> ByteArray(32 - raw.size) + raw
        else -> raw.copyOfRange(raw.size - 32, raw.size)
    }

    private fun invalid(message: String, cause: Throwable? = null): FindHubFailure =
        FindHubFailure(FindHubFailureCode.AUTHENTICATION_REQUIRED, message = message, cause = cause)
}
