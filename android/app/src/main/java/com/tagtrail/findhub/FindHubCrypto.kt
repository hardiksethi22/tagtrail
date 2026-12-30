package com.tagtrail.findhub

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.ec.CustomNamedCurves
import org.bouncycastle.crypto.engines.AESEngine
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.modes.EAXBlockCipher
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.KeyParameter
import java.math.BigInteger
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.Base64
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Pure-Kotlin cryptographic implementation matching `vendor/GoogleFindMyTools`:
 * - `KeyBackup/shared_key_request.py`
 * - `KeyBackup/response_parser.py`
 * - `KeyBackup/cloud_key_decryptor.py`
 * - `FMDNCrypto/eid_generator.py`
 * - `FMDNCrypto/foreign_tracker_cryptor.py`
 * - `NovaApi/ExecuteAction/LocateTracker/decrypt_locations.py`
 */
object FindHubCrypto {
    const val MCU_FAST_PAIR_MODEL_ID = "003200"
    private const val EID_K = 10
    private const val GCM_IV_LENGTH = 12
    private const val GCM_TAG_BITS = 128
    private const val GCM_TAG_BYTES = 16
    private const val EAX_TAG_BITS = 128
    private const val EAX_TAG_BYTES = 16

    private val secp160r1 = CustomNamedCurves.getByName("secp160r1")
    private val curve = secp160r1.curve
    private val generator = secp160r1.g
    private val order = secp160r1.n
    private val fieldP = curve.field.characteristic
    private val curveA = curve.a.toBigInteger()
    private val curveB = curve.b.toBigInteger()
    private val sqrtExponent = fieldP.add(BigInteger.ONE).shiftRight(2)

    fun buildUnlockUrl(sessionId: String = UUID.randomUUID().toString()): String {
        val extras = FindHubProtos.encodeEncryptionUnlockRequestExtras(
            sessionId = sessionId,
            securityDomainName = "finder_hw",
            operation = 1,
            unknown = 0,
        )
        val b64 = Base64.getEncoder().encodeToString(extras)
        val encoded = URLEncoder.encode(b64, Charsets.UTF_8.name())
        return "https://accounts.google.com/encryption/unlock/android?kdi=$encoded"
    }

    /**
     * Parses `finder_hw` vault keys JSON, ranking entries by `(hasEpoch, epoch, index)`.
     * Tolerates both indexed-object form `{"0": 12, "1": ...}` and JSON array `[12, ...]`,
     * and skips a single malformed entry when another valid entry exists.
     */
    fun parseVaultSharedKeys(vaultKeysJson: String): ByteArray {
        val root = try {
            Json.parseToJsonElement(vaultKeysJson) as? JsonObject
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Invalid vault keys JSON", cause = e)
        } ?: throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Vault keys must be a JSON object")

        val finderHw = root["finder_hw"] as? JsonArray
            ?: throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "No finder_hw entry in vault keys")

        var bestHasEpoch = false
        var bestEpoch = Long.MIN_VALUE
        var bestIndex = -1
        var bestKey: ByteArray? = null

        for ((index, element) in finderHw.withIndex()) {
            val obj = element as? JsonObject ?: continue
            val epochPrimitive = obj["epoch"] as? JsonPrimitive
            val parsedEpoch = if (epochPrimitive != null && !epochPrimitive.isString) {
                epochPrimitive.content.toLongOrNull()
            } else {
                epochPrimitive?.content?.trim()?.toLongOrNull()
            }
            val hasEpoch = parsedEpoch != null
            val epoch = parsedEpoch ?: Long.MIN_VALUE
            val keyElement = obj["key"] ?: continue
            val decoded = try {
                when (keyElement) {
                    is JsonArray -> ByteArray(keyElement.size) { idx ->
                        val v = keyElement[idx].jsonPrimitive.intOrNull
                            ?: throw IllegalArgumentException("Non-integer key byte")
                        if (v !in 0..255) throw IllegalArgumentException("Byte out of range")
                        v.toByte()
                    }
                    is JsonObject -> {
                        val bytes = ByteArray(keyElement.size)
                        for (i in 0 until keyElement.size) {
                            val v = keyElement[i.toString()]?.jsonPrimitive?.intOrNull
                                ?: throw IllegalArgumentException("Missing or invalid key byte index $i")
                            if (v !in 0..255) throw IllegalArgumentException("Key byte out of range")
                            bytes[i] = v.toByte()
                        }
                        bytes
                    }
                    else -> continue
                }
            } catch (_: Exception) {
                continue
            }
            if (decoded.size !in VALID_AES_KEY_SIZES) continue

            val isBetter = when {
                bestKey == null -> true
                hasEpoch != bestHasEpoch -> hasEpoch
                epoch != bestEpoch -> epoch > bestEpoch
                else -> index > bestIndex
            }
            if (isBetter) {
                bestHasEpoch = hasEpoch
                bestEpoch = epoch
                bestIndex = index
                bestKey = decoded
            }
        }

        return bestKey
            ?: throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "No suitable finder_hw key found")
    }

    private val VALID_AES_KEY_SIZES = setOf(16, 24, 32)

    private fun validateAesKey(key: ByteArray, label: String) {
        if (key.size !in VALID_AES_KEY_SIZES) {
            throw FindHubFailure(
                FindHubFailureCode.DECRYPTION_ERROR,
                message = "$label must be 16, 24, or 32 bytes",
            )
        }
    }

    fun decryptOwnerKey(sharedKey: ByteArray, encryptedOwnerKey: ByteArray): ByteArray {
        validateAesKey(sharedKey, "Shared key")
        return decryptAesGcm(sharedKey, encryptedOwnerKey)
    }

    fun decryptIdentityKey(
        ownerKey: ByteArray,
        encryptedEik: ByteArray,
        isMcu: Boolean,
    ): ByteArray {
        validateAesKey(ownerKey, "Owner key")
        val raw = if (isMcu) ByteArray(encryptedEik.size) { (encryptedEik[it].toInt() xor 0xFF).toByte() } else encryptedEik
        return when (raw.size) {
            48 -> decryptAesCbcNoPadding(ownerKey, raw)
            60 -> decryptAesGcm(ownerKey, raw)
            else -> throw FindHubFailure(
                FindHubFailureCode.DECRYPTION_ERROR,
                message = "Encrypted identity key has invalid length: ${raw.size}",
            )
        }
    }

    fun decryptOwnReport(identityKey: ByteArray, encryptedLocation: ByteArray): ByteArray {
        validateAesKey(identityKey, "Identity key")
        val keyHash = MessageDigest.getInstance("SHA-256").digest(identityKey)
        return decryptAesGcm(keyHash, encryptedLocation)
    }

    fun decryptForeignReport(
        identityKey: ByteArray,
        deviceTimeOffset: Long,
        publicKeyRandom: ByteArray,
        encryptedLocation: ByteArray,
        isMcu: Boolean,
    ): ByteArray {
        validateAesKey(identityKey, "Identity key")
        if (publicKeyRandom.size != 20) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Invalid publicKeyRandom length")
        }
        if (encryptedLocation.size < EAX_TAG_BYTES) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Encrypted location truncated")
        }

        try {
            val counter = if (isMcu) 0L else deviceTimeOffset
            val r = calculateR(identityKey, counter)
            val rPoint = generator.multiply(r).normalize()
            val rxBytes = rPoint.xCoord.toBigInteger().toFixedBytes(20)

            val sx = BigInteger(1, publicKeyRandom)
            val sy = rxToRy(sx)
            val sPoint = curve.createPoint(sx, sy).normalize()
            val sharedX = sPoint.multiply(r).normalize().xCoord.toBigInteger().toFixedBytes(20)

            val aesKey = hkdfSha256(
                ikm = sharedX,
                salt = ByteArray(32),
                info = ByteArray(0),
                length = 32,
            )

            val nonce = ByteArray(16)
            System.arraycopy(rxBytes, 12, nonce, 0, 8)
            System.arraycopy(publicKeyRandom, 12, nonce, 8, 8)

            return decryptAesEax(aesKey, nonce, encryptedLocation)
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Foreign report decryption failed", cause = e)
        }
    }

    fun calculateR(identityKey: ByteArray, counter: Long): BigInteger {
        validateAesKey(identityKey, "Identity key")
        val masked = (counter and 0xFFFF_FFFFL) and 0xFFFF_FC00L
        val tsBytes = byteArrayOf(
            ((masked ushr 24) and 0xFFL).toByte(),
            ((masked ushr 16) and 0xFFL).toByte(),
            ((masked ushr 8) and 0xFFL).toByte(),
            (masked and 0xFFL).toByte(),
        )
        val block = ByteArray(32)
        for (i in 0 until 11) block[i] = 0xFF.toByte()
        block[11] = EID_K.toByte()
        System.arraycopy(tsBytes, 0, block, 12, 4)
        // block[16..26] are already 0x00
        block[27] = EID_K.toByte()
        System.arraycopy(tsBytes, 0, block, 28, 4)

        return try {
            val cipher = Cipher.getInstance("AES/ECB/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(identityKey, "AES"))
            val rDash = cipher.doFinal(block)
            BigInteger(1, rDash).mod(order)
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Failed to derive EID scalar", cause = e)
        }
    }

    fun generateEid(identityKey: ByteArray, counter: Long): ByteArray {
        val r = calculateR(identityKey, counter)
        val rPoint = generator.multiply(r).normalize()
        return rPoint.xCoord.toBigInteger().toFixedBytes(20)
    }

    fun rxToRy(rx: BigInteger): BigInteger {
        if (rx <= BigInteger.ZERO || rx >= fieldP) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Invalid SECP160r1 x-coordinate")
        }
        val x3 = rx.modPow(BigInteger.valueOf(3), fieldP)
        val ax = curveA.multiply(rx).mod(fieldP)
        val ryy = x3.add(ax).add(curveB).mod(fieldP)
        var ry = ryy.modPow(sqrtExponent, fieldP)
        if (ry.modPow(BigInteger.TWO, fieldP) != ryy) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "Invalid SECP160r1 x-coordinate")
        }
        if (ry.testBit(0)) {
            ry = fieldP.subtract(ry)
        }
        return ry
    }

    fun decryptAesGcm(key: ByteArray, ivAndCiphertext: ByteArray, aad: ByteArray? = null): ByteArray {
        validateAesKey(key, "AES-GCM key")
        if (ivAndCiphertext.size < GCM_IV_LENGTH + GCM_TAG_BYTES) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "AES-GCM payload too short")
        }
        return try {
            val iv = ivAndCiphertext.copyOfRange(0, GCM_IV_LENGTH)
            val body = ivAndCiphertext.copyOfRange(GCM_IV_LENGTH, ivAndCiphertext.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            if (aad != null && aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            cipher.doFinal(body)
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "AES-GCM decryption failed", cause = e)
        }
    }

    fun decryptAesCbcNoPadding(key: ByteArray, ivAndCiphertext: ByteArray, ivLength: Int = 16): ByteArray {
        validateAesKey(key, "AES-CBC key")
        if (ivAndCiphertext.size <= ivLength || (ivAndCiphertext.size - ivLength) % 16 != 0) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "AES-CBC payload invalid length")
        }
        return try {
            val iv = ivAndCiphertext.copyOfRange(0, ivLength)
            val body = ivAndCiphertext.copyOfRange(ivLength, ivAndCiphertext.size)
            val cipher = Cipher.getInstance("AES/CBC/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
            cipher.doFinal(body)
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "AES-CBC decryption failed", cause = e)
        }
    }

    fun decryptAesEax(key: ByteArray, nonce: ByteArray, ciphertextAndTag: ByteArray): ByteArray {
        if (key.size != 32) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "AES-EAX key must be 32 bytes")
        }
        return try {
            val eax = EAXBlockCipher(AESEngine.newInstance())
            eax.init(false, AEADParameters(KeyParameter(key), EAX_TAG_BITS, nonce, ByteArray(0)))
            val out = ByteArray(eax.getOutputSize(ciphertextAndTag.size))
            val len = eax.processBytes(ciphertextAndTag, 0, ciphertextAndTag.size, out, 0)
            val total = len + eax.doFinal(out, len)
            out.copyOf(total)
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.DECRYPTION_ERROR, message = "AES-EAX decryption failed", cause = e)
        }
    }

    fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val hkdf = HKDFBytesGenerator(SHA256Digest())
        hkdf.init(HKDFParameters(ikm, salt, info))
        val out = ByteArray(length)
        hkdf.generateBytes(out, 0, length)
        return out
    }

    fun BigInteger.toFixedBytes(length: Int): ByteArray {
        val raw = this.toByteArray()
        return when {
            raw.size == length -> raw
            raw.size == length + 1 && raw[0] == 0.toByte() -> raw.copyOfRange(1, raw.size)
            raw.size < length -> ByteArray(length - raw.size) + raw
            else -> raw.copyOfRange(raw.size - length, raw.size)
        }
    }

    fun hexToBytes(hex: String): ByteArray {
        val clean = hex.trim()
        require(clean.length % 2 == 0) { "Odd-length hex string" }
        return ByteArray(clean.length / 2) { i ->
            clean.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
    }

    fun bytesToHex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }
}
