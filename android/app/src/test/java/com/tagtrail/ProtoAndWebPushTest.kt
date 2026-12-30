package com.tagtrail

import com.tagtrail.findhub.FindHubCrypto
import com.tagtrail.findhub.FindHubFailure
import com.tagtrail.findhub.FindHubFailureCode
import com.tagtrail.findhub.ProtoWire
import com.tagtrail.findhub.WebPushEce
import com.tagtrail.findhub.WebPushKeys
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class ProtoAndWebPushTest {
    @Test
    fun protoWireRejectsNegative64BitTag() {
        val badTag = ProtoWire.encodeRawVarint(-1L)
        try {
            ProtoWire.readFields(badTag) { _, _ -> }
            fail("Expected IllegalArgumentException for negative 64-bit tag")
        } catch (_: IllegalArgumentException) {
            // expected
        }

        val highBitTag = ProtoWire.encodeRawVarint((1L shl 33) or ProtoWire.WIRE_VARINT.toLong())
        try {
            ProtoWire.readFields(highBitTag) { _, _ -> }
            fail("Expected IllegalArgumentException for >32-bit tag")
        } catch (_: IllegalArgumentException) {
            // expected
        }
    }

    @Test
    fun protoWireRejectsMismatchedEndGroup() {
        val bytes = ByteArrayOutputStream().apply {
            // START_GROUP field 1
            write((1 shl 3) or ProtoWire.WIRE_START_GROUP)
            // Inner field 2 varint = 7
            write((2 shl 3) or ProtoWire.WIRE_VARINT)
            write(7)
            // END_GROUP field 3 (mismatch!)
            write((3 shl 3) or ProtoWire.WIRE_END_GROUP)
        }.toByteArray()

        try {
            ProtoWire.readFields(bytes) { _, wire -> skipField(wire) }
            fail("Expected IllegalArgumentException for mismatched end group")
        } catch (_: IllegalArgumentException) {
            // expected
        }
    }

    @Test
    fun protoWireEnforcesNestingDepthCap() {
        var nested = byteArrayOf()
        repeat(ProtoWire.MAX_DEPTH + 1) {
            nested = ProtoWire.encode {
                writeBytes(1, nested, writeEmpty = true)
            }
        }

        fun descend(data: ByteArray) {
            ProtoWire.readFields(data) { field, wire ->
                if (field == 1 && wire == ProtoWire.WIRE_BYTES) {
                    descend(readBytes())
                } else {
                    skipField(wire)
                }
            }
        }

        try {
            descend(nested)
            fail("Expected IllegalArgumentException when exceeding MAX_DEPTH")
        } catch (_: IllegalArgumentException) {
            // expected
        }
    }

    @Test
    fun webPushEceRoundTripMatchesAesGcmDraft() {
        val kpg = KeyPairGenerator.getInstance("EC").apply {
            initialize(ECGenParameterSpec("secp256r1"))
        }
        val receiverPair = kpg.generateKeyPair()
        val senderPair = kpg.generateKeyPair()
        val receiverPub = uncompressedP256(receiverPair.public as ECPublicKey)
        val senderPub = uncompressedP256(senderPair.public as ECPublicKey)
        val authSecret = ByteArray(16) { (0xA0 + it).toByte() }
        val salt = ByteArray(16) { (0x10 + it).toByte() }

        val keys = WebPushKeys(
            public = Base64.getUrlEncoder().withoutPadding().encodeToString(receiverPub),
            private = Base64.getUrlEncoder().withoutPadding().encodeToString(receiverPair.private.encoded),
            secret = Base64.getUrlEncoder().withoutPadding().encodeToString(authSecret),
        )

        val payload = """{"data":{"com.google.android.apps.adm.FCM_PAYLOAD":"AQIDBA"}}""".toByteArray(Charsets.UTF_8)
        val ciphertext = encryptAesGcmDraft(
            plaintext = payload,
            salt = salt,
            senderPrivate = senderPair.private,
            senderPubUncompressed = senderPub,
            receiverPubUncompressed = receiverPub,
            authSecret = authSecret,
        )

        val cryptoKeyHeader = "dh=${Base64.getUrlEncoder().withoutPadding().encodeToString(senderPub)}"
        val encryptionHeader = "salt=${Base64.getUrlEncoder().withoutPadding().encodeToString(salt)};rs=4096"

        val decrypted = WebPushEce.decryptAesGcmDraft(
            rawData = ciphertext,
            cryptoKeyHeader = cryptoKeyHeader,
            encryptionHeader = encryptionHeader,
            keys = keys,
        )
        assertArrayEquals(payload, decrypted)
        assertArrayEquals(byteArrayOf(1, 2, 3, 4), WebPushEce.extractFcmPayload(decrypted))
    }

    @Test
    fun webPushEceRejectsTruncatedPayloads() {
        val kpg = KeyPairGenerator.getInstance("EC").apply {
            initialize(ECGenParameterSpec("secp256r1"))
        }
        val receiverPair = kpg.generateKeyPair()
        val senderPair = kpg.generateKeyPair()
        val receiverPub = uncompressedP256(receiverPair.public as ECPublicKey)
        val senderPub = uncompressedP256(senderPair.public as ECPublicKey)
        val salt = ByteArray(16) { 0x05 }
        val keys = WebPushKeys(
            public = Base64.getUrlEncoder().withoutPadding().encodeToString(receiverPub),
            private = Base64.getUrlEncoder().withoutPadding().encodeToString(receiverPair.private.encoded),
            secret = Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(16) { 0x06 }),
        )
        val cryptoKey = "dh=${Base64.getUrlEncoder().withoutPadding().encodeToString(senderPub)}"
        val encryption = "salt=${Base64.getUrlEncoder().withoutPadding().encodeToString(salt)}"

        assertDecryptionError {
            WebPushEce.decryptAesGcmDraft(ByteArray(0), cryptoKey, encryption, keys)
        }
        assertDecryptionError {
            WebPushEce.decryptAesGcmDraft(ByteArray(17), cryptoKey, encryption, keys)
        }
        assertDecryptionError {
            WebPushEce.decryptAesGcmDraft(ByteArray(4096 + 16), cryptoKey, encryption, keys)
        }
    }

    @Test
    fun extractFcmPayloadSupportsUnpaddedStandardAndUrlSafeBase64() {
        // 0xfb, 0xff, 0x3e, 0xef -> standard "++8+7w" / "u/8+7w", urlsafe "u_8-7w" (unpadded, len%4==2 with extra byte)
        val raw = byteArrayOf(0xFB.toByte(), 0xFF.toByte(), 0x3E.toByte(), 0xEF.toByte(), 0x01)
        val stdUnpadded = Base64.getEncoder().withoutPadding().encodeToString(raw)
        val urlUnpadded = Base64.getUrlEncoder().withoutPadding().encodeToString(raw)

        val stdJson = """{"data":{"com.google.android.apps.adm.FCM_PAYLOAD":"$stdUnpadded"}}"""
        val urlJson = """{"data":{"com.google.android.apps.adm.FCM_PAYLOAD":"$urlUnpadded"}}"""
        assertArrayEquals(raw, WebPushEce.extractFcmPayload(stdJson.toByteArray(Charsets.UTF_8)))
        assertArrayEquals(raw, WebPushEce.extractFcmPayload(urlJson.toByteArray(Charsets.UTF_8)))

        assertNull(WebPushEce.extractFcmPayload("""{"data":{}}""".toByteArray(Charsets.UTF_8)))
        assertNull(WebPushEce.extractFcmPayload("""{"data":{"com.google.android.apps.adm.FCM_PAYLOAD":123}}""".toByteArray(Charsets.UTF_8)))
        assertNull(WebPushEce.extractFcmPayload("invalid-json".toByteArray(Charsets.UTF_8)))
    }

    private fun encryptAesGcmDraft(
        plaintext: ByteArray,
        salt: ByteArray,
        senderPrivate: java.security.PrivateKey,
        senderPubUncompressed: ByteArray,
        receiverPubUncompressed: ByteArray,
        authSecret: ByteArray,
    ): ByteArray {
        val receiverPub = WebPushEce.decodeP256Uncompressed(
            receiverPubUncompressed,
            java.security.KeyFactory.getInstance("EC"),
        )
        val ka = KeyAgreement.getInstance("ECDH")
        ka.init(senderPrivate)
        ka.doPhase(receiverPub, true)
        val ecdhSecret = ka.generateSecret()

        val prk = FindHubCrypto.hkdfSha256(
            ikm = ecdhSecret,
            salt = authSecret,
            info = "Content-Encoding: auth\u0000".toByteArray(Charsets.UTF_8),
            length = 32,
        )
        val context = ByteArrayOutputStream().apply {
            write("P-256\u0000".toByteArray(Charsets.UTF_8))
            write(byteArrayOf(0, receiverPubUncompressed.size.toByte()))
            write(receiverPubUncompressed)
            write(byteArrayOf(0, senderPubUncompressed.size.toByte()))
            write(senderPubUncompressed)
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
        val iv = nonceBase.copyOf()
        val mask = ByteBuffer.wrap(nonceBase, 4, 8).long
        ByteBuffer.wrap(iv, 4, 8).putLong(mask xor 0L)

        // 2-byte zero pad prefix
        val padded = byteArrayOf(0, 0) + plaintext
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(cek, "AES"), GCMParameterSpec(128, iv))
        return cipher.doFinal(padded)
    }

    private fun uncompressedP256(pub: ECPublicKey): ByteArray {
        val out = ByteArray(65)
        out[0] = 0x04
        val x = toFixed32(pub.w.affineX.toByteArray())
        val y = toFixed32(pub.w.affineY.toByteArray())
        System.arraycopy(x, 0, out, 1, 32)
        System.arraycopy(y, 0, out, 33, 32)
        return out
    }

    private fun toFixed32(raw: ByteArray): ByteArray = when {
        raw.size == 32 -> raw
        raw.size == 33 && raw[0] == 0.toByte() -> raw.copyOfRange(1, 33)
        raw.size < 32 -> ByteArray(32 - raw.size) + raw
        else -> raw.copyOfRange(raw.size - 32, raw.size)
    }

    private fun assertDecryptionError(block: () -> Unit) {
        try {
            block()
            fail("Expected FindHubFailure(DECRYPTION_ERROR)")
        } catch (e: FindHubFailure) {
            assertEquals(FindHubFailureCode.DECRYPTION_ERROR, e.code)
        }
    }
}
