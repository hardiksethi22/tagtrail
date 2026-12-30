package com.tagtrail.findhub

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * RFC 8291 draft `aesgcm` (`rs = 4096`) Web Push decryption matching `http_ece` and
 * `vendor/GoogleFindMyTools/Auth/firebase_messaging/fcmpushclient.py`.
 */
object WebPushEce {
    private const val DEFAULT_RS = 4096
    private const val GCM_TAG_BYTES = 16
    private const val PAD_SIZE = 2
    private const val FCM_PAYLOAD_KEY = "com.google.android.apps.adm.FCM_PAYLOAD"

    fun extractHeaderParam(header: String, name: String): String {
        for (part in header.replace(',', ';').split(';')) {
            val eq = part.indexOf('=')
            if (eq <= 0) continue
            val key = part.substring(0, eq).trim()
            if (key == name) {
                return part.substring(eq + 1).trim().trim('"')
            }
        }
        throw FindHubFailure(FindHubFailureCode.PROTOCOL_ERROR, message = "Missing header param '$name'")
    }

    fun decodeBase64UrlTolerant(value: String): ByteArray {
        val clean = value.trim().replace("=", "")
        if (clean.isEmpty()) return ByteArray(0)
        return Base64.getUrlDecoder().decode(clean)
    }

    fun decodeBase64Flexible(value: String): ByteArray {
        val clean = value.trim().replace("=", "")
        if (clean.isEmpty()) return ByteArray(0)
        return if ('-' in clean || '_' in clean) {
            Base64.getUrlDecoder().decode(clean)
        } else {
            Base64.getDecoder().decode(clean)
        }
    }

    fun decryptAesGcmDraft(
        rawData: ByteArray,
        cryptoKeyHeader: String,
        encryptionHeader: String,
        keys: WebPushKeys,
        rs: Int = DEFAULT_RS,
    ): ByteArray {
        val dhParam = extractHeaderParam(cryptoKeyHeader, "dh")
        val saltParam = extractHeaderParam(encryptionHeader, "salt")
        val rsOverride = runCatching { extractHeaderParam(encryptionHeader, "rs").toInt() }.getOrNull()
        val (dhBytes, saltBytes, privBytes, pubBytes, secretBytes) = try {
            Quint(
                decodeBase64Flexible(dhParam),
                decodeBase64Flexible(saltParam),
                decodeBase64Flexible(keys.private),
                decodeBase64Flexible(keys.public),
                decodeBase64Flexible(keys.secret),
            )
        } catch (e: IllegalArgumentException) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Invalid base64 in WebPush message", cause = e)
        }
        return decryptRaw(
            rawData = rawData,
            salt = saltBytes,
            dhUncompressedPublicKey = dhBytes,
            receiverPrivateKeyPkcs8 = privBytes,
            receiverPublicKeyUncompressed = pubBytes,
            authSecret = secretBytes,
            rs = rsOverride ?: rs,
        )
    }

    private data class Quint(
        val a: ByteArray,
        val b: ByteArray,
        val c: ByteArray,
        val d: ByteArray,
        val e: ByteArray,
    )

    fun decryptRaw(
        rawData: ByteArray,
        salt: ByteArray,
        dhUncompressedPublicKey: ByteArray,
        receiverPrivateKeyPkcs8: ByteArray,
        receiverPublicKeyUncompressed: ByteArray,
        authSecret: ByteArray,
        rs: Int = DEFAULT_RS,
    ): ByteArray {
        if (salt.size != 16) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE salt must be 16 bytes")
        }
        if (rs <= PAD_SIZE) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE record size too small")
        }
        if (dhUncompressedPublicKey.size != 65 || dhUncompressedPublicKey[0] != 0x04.toByte()) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE sender DH key must be 65B uncompressed P-256")
        }
        if (receiverPublicKeyUncompressed.size != 65 || receiverPublicKeyUncompressed[0] != 0x04.toByte()) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE receiver key must be 65B uncompressed P-256")
        }
        val chunkSize = rs + GCM_TAG_BYTES
        if (rawData.isEmpty() || rawData.size % chunkSize == 0) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE message truncated")
        }

        val ecdhSecret = try {
            val kf = KeyFactory.getInstance("EC")
            val privateKey = kf.generatePrivate(PKCS8EncodedKeySpec(receiverPrivateKeyPkcs8))
            val senderPublicKey = decodeP256Uncompressed(dhUncompressedPublicKey, kf)

            val ka = KeyAgreement.getInstance("ECDH")
            ka.init(privateKey)
            ka.doPhase(senderPublicKey, true)
            ka.generateSecret()
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE ECDH key agreement failed", cause = e)
        }

        val prk = FindHubCrypto.hkdfSha256(
            ikm = ecdhSecret,
            salt = authSecret,
            info = "Content-Encoding: auth\u0000".toByteArray(Charsets.UTF_8),
            length = 32,
        )

        val context = ByteArrayOutputStream().apply {
            write("P-256\u0000".toByteArray(Charsets.UTF_8))
            write(byteArrayOf(0, receiverPublicKeyUncompressed.size.toByte()))
            write(receiverPublicKeyUncompressed)
            write(byteArrayOf(0, dhUncompressedPublicKey.size.toByte()))
            write(dhUncompressedPublicKey)
        }.toByteArray()

        val cek = FindHubCrypto.hkdfSha256(
            ikm = prk,
            salt = salt,
            info = "Content-Encoding: aesgcm\u0000".toByteArray(Charsets.UTF_8) + context,
            length = 16,
        )
        val nonceBase = FindHubCrypto.hkdfSha256(
            ikm = prk,
            salt = salt,
            info = "Content-Encoding: nonce\u0000".toByteArray(Charsets.UTF_8) + context,
            length = 12,
        )

        val output = ByteArrayOutputStream()
        var counter = 0L
        var offset = 0
        while (offset < rawData.size) {
            val end = minOf(offset + chunkSize, rawData.size)
            val record = rawData.copyOfRange(offset, end)
            if (record.size < GCM_TAG_BYTES + PAD_SIZE) {
                throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE record too short")
            }
            val iv = deriveRecordIv(nonceBase, counter)
            val plain = try {
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(cek, "AES"), GCMParameterSpec(128, iv))
                cipher.doFinal(record)
            } catch (e: Exception) {
                throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE AES-128-GCM decrypt failed", cause = e)
            }
            if (plain.size < PAD_SIZE) {
                throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE padding truncated")
            }
            val padLen = ((plain[0].toInt() and 0xFF) shl 8) or (plain[1].toInt() and 0xFF)
            if (PAD_SIZE + padLen > plain.size) {
                throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE padding length out of bounds")
            }
            for (i in PAD_SIZE until PAD_SIZE + padLen) {
                if (plain[i] != 0.toByte()) {
                    throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "ECE non-zero padding byte")
                }
            }
            output.write(plain, PAD_SIZE + padLen, plain.size - (PAD_SIZE + padLen))
            offset = end
            counter++
        }
        return output.toByteArray()
    }

    /**
     * Parses decrypted UTF-8 JSON and extracts `obj["data"]["com.google.android.apps.adm.FCM_PAYLOAD"]`,
     * guarding JSON types and tolerating unpadded standard or urlsafe Base64.
     */
    fun extractFcmPayload(decryptedUtf8: ByteArray): ByteArray? {
        val text = decryptedUtf8.toString(Charsets.UTF_8)
        val root = runCatching { Json.parseToJsonElement(text) }.getOrNull() as? JsonObject ?: return null
        val dataObj = root["data"] as? JsonObject ?: return null
        val payloadPrimitive = dataObj[FCM_PAYLOAD_KEY] as? JsonPrimitive ?: return null
        if (!payloadPrimitive.isString) return null
        return runCatching { decodeBase64Flexible(payloadPrimitive.content) }.getOrNull()
    }

    private fun deriveRecordIv(nonceBase: ByteArray, counter: Long): ByteArray {
        val iv = nonceBase.copyOf()
        val mask = ByteBuffer.wrap(nonceBase, 4, 8).long
        ByteBuffer.wrap(iv, 4, 8).putLong(mask xor counter)
        return iv
    }

    internal fun decodeP256Uncompressed(bytes: ByteArray, kf: KeyFactory): ECPublicKey {
        if (bytes.size != 65 || bytes[0] != 0x04.toByte()) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Invalid uncompressed P-256 point")
        }
        return try {
            val params = AlgorithmParameters.getInstance("EC").apply {
                init(ECGenParameterSpec("secp256r1"))
            }.getParameterSpec(ECParameterSpec::class.java)
            val x = BigInteger(1, bytes.copyOfRange(1, 33))
            val y = BigInteger(1, bytes.copyOfRange(33, 65))
            val field = params.curve.field as ECFieldFp
            val p = field.p
            if (x >= p || y >= p) {
                throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "P-256 point out of field range")
            }
            val lhs = y.modPow(BigInteger.TWO, p)
            val rhs = x.modPow(BigInteger.valueOf(3), p)
                .add(params.curve.a.multiply(x))
                .add(params.curve.b)
                .mod(p)
            if (lhs != rhs) {
                throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "P-256 point is not on curve")
            }
            kf.generatePublic(ECPublicKeySpec(ECPoint(x, y), params)) as ECPublicKey
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Failed to decode P-256 public key", cause = e)
        }
    }
}
