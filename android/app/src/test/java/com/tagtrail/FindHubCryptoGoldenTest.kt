package com.tagtrail

import com.tagtrail.findhub.FindHubCrypto
import com.tagtrail.findhub.FindHubFailure
import com.tagtrail.findhub.FindHubFailureCode
import com.tagtrail.findhub.FindHubProtos
import org.bouncycastle.crypto.ec.CustomNamedCurves
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test
import java.math.BigInteger
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class FindHubCryptoGoldenTest {
    private val ownerKey = FindHubCrypto.hexToBytes(
        "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
    )
    private val identityKey = FindHubCrypto.hexToBytes(
        "202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f",
    )
    private val eikGcm = FindHubCrypto.hexToBytes(
        "000102030405060708090a0b6723f438e1c0e43ca568bda09dc45642b3e7b507c44e694b005edfbe21543e8d74943e2a269bf4fe0b89d0e48c7cdd01",
    )
    private val eikCbc = FindHubCrypto.hexToBytes(
        "000102030405060708090a0b0c0d0e0f72d75c294159fac28a43f67c6e07ee4b6a31d07604edd0e1b41599e307bde8bc",
    )
    private val eikCbcMcu = FindHubCrypto.hexToBytes(
        "fffefdfcfbfaf9f8f7f6f5f4f3f2f1f08d28a3d6bea6053d75bc098391f811b495ce2f89fb122f1e4bea661cf8421743",
    )
    private val ownEncryptedLocation = FindHubCrypto.hexToBytes(
        "000102030405060708090a0b13fa6d77611085cf826507107f7d0ae172215f60f2309f",
    )
    private val foreignPublicKeyRandom = FindHubCrypto.hexToBytes(
        "dde7ecd33c015ba08035f8fa977bc8b2bc8387be",
    )
    private val foreignEncryptedLocation = FindHubCrypto.hexToBytes(
        "6850188a335f13a5cd4d864f7f57043ac8acfdb14637bd",
    )

    @Test
    fun locationProtoEncodingMatchesGoldenVectors() {
        val loc1 = FindHubProtos.encodeLocation(latitudeE7 = 0, longitudeE7 = 1_200_000_000, altitude = 4)
        assertEquals("15008c86471804", FindHubCrypto.bytesToHex(loc1))
        val decoded1 = FindHubProtos.decodeLocation(loc1)
        assertEquals(0, decoded1.latitudeE7)
        assertEquals(1_200_000_000, decoded1.longitudeE7)
        assertEquals(4, decoded1.altitude)
        assertEquals(true, decoded1.hasAltitude)

        val loc2 = FindHubProtos.encodeLocation(latitudeE7 = 374_220_000, longitudeE7 = -1_220_840_000, altitude = 10)
        assertEquals("0de0244e1615c0753bb7180a", FindHubCrypto.bytesToHex(loc2))
        val decoded2 = FindHubProtos.decodeLocation(loc2)
        assertEquals(374_220_000, decoded2.latitudeE7)
        assertEquals(-1_220_840_000, decoded2.longitudeE7)
        assertEquals(10, decoded2.altitude)
        assertEquals(true, decoded2.hasAltitude)
    }

    @Test
    fun identityKeyDecryptionMatchesGcmCbcAndMcuVectors() {
        assertEquals(60, eikGcm.size)
        assertEquals(48, eikCbc.size)
        assertEquals(48, eikCbcMcu.size)

        assertArrayEquals(identityKey, FindHubCrypto.decryptIdentityKey(ownerKey, eikGcm, isMcu = false))
        assertArrayEquals(identityKey, FindHubCrypto.decryptIdentityKey(ownerKey, eikCbc, isMcu = false))
        assertArrayEquals(identityKey, FindHubCrypto.decryptIdentityKey(ownerKey, eikCbcMcu, isMcu = true))
    }

    @Test
    fun identityKeyRejectsInvalidLengthAndCorruptCiphertext() {
        assertDecryptionFailure {
            FindHubCrypto.decryptIdentityKey(ownerKey, ByteArray(32), isMcu = false)
        }
        val corrupt = eikGcm.copyOf().also { it[it.lastIndex] = (it.last().toInt() xor 0x01).toByte() }
        assertDecryptionFailure {
            FindHubCrypto.decryptIdentityKey(ownerKey, corrupt, isMcu = false)
        }
    }

    @Test
    fun ownReportDecryptionMatchesGoldenVector() {
        val hash = MessageDigest.getInstance("SHA-256").digest(identityKey)
        assertEquals(
            "72dbb7336c76780023f83da4c355f2eeea85733b13d3477697917790c1229084",
            FindHubCrypto.bytesToHex(hash),
        )
        val decrypted = FindHubCrypto.decryptOwnReport(identityKey, ownEncryptedLocation)
        assertEquals("15008c86471804", FindHubCrypto.bytesToHex(decrypted))
        val loc = FindHubProtos.decodeLocation(decrypted)
        assertEquals(0, loc.latitudeE7)
        assertEquals(1_200_000_000, loc.longitudeE7)
        assertEquals(4, loc.altitude)

        val corrupt = ownEncryptedLocation.copyOf().also { it[15] = (it[15].toInt() xor 0xFF).toByte() }
        assertDecryptionFailure { FindHubCrypto.decryptOwnReport(identityKey, corrupt) }
    }

    @Test
    fun foreignReportScalarEidAndDecryptionMatchGoldenVector() {
        val counter = 0x0084d000L
        val expectedR = BigInteger("167f69d2c0d659a67c259a96a4ee5d625348543b", 16)
        assertEquals(expectedR, FindHubCrypto.calculateR(identityKey, counter))
        assertEquals(
            "15f3ece7872a2ce56a96f1f01ca83dd8abdde1c8",
            FindHubCrypto.bytesToHex(FindHubCrypto.generateEid(identityKey, counter)),
        )

        val decrypted = FindHubCrypto.decryptForeignReport(
            identityKey = identityKey,
            deviceTimeOffset = counter,
            publicKeyRandom = foreignPublicKeyRandom,
            encryptedLocation = foreignEncryptedLocation,
            isMcu = false,
        )
        assertEquals("15008c86471804", FindHubCrypto.bytesToHex(decrypted))

        val corrupt = foreignEncryptedLocation.copyOf().also { it[0] = (it[0].toInt() xor 0x01).toByte() }
        assertDecryptionFailure {
            FindHubCrypto.decryptForeignReport(
                identityKey = identityKey,
                deviceTimeOffset = counter,
                publicKeyRandom = foreignPublicKeyRandom,
                encryptedLocation = corrupt,
                isMcu = false,
            )
        }
    }

    @Test
    fun keyBackupUnlockUrlMatchesGoldenKdiEncoding() {
        val url = FindHubCrypto.buildUnlockUrl("00000000-0000-4000-8000-000000000001")
        assertEquals(
            "https://accounts.google.com/encryption/unlock/android?kdi=CAESCwoJZmluZGVyX2h3MiQwMDAwMDAwMC0wMDAwLTQwMDAtODAwMC0wMDAwMDAwMDAwMDE%3D",
            url,
        )
    }

    @Test
    fun ownerKeyDecryptRoundTripAndCorruptCiphertext() {
        val sharedKey = ByteArray(32) { (it + 0x10).toByte() }
        val iv = ByteArray(12) { it.toByte() }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(sharedKey, "AES"), GCMParameterSpec(128, iv))
        val encrypted = iv + cipher.doFinal(ownerKey)

        assertArrayEquals(ownerKey, FindHubCrypto.decryptOwnerKey(sharedKey, encrypted))

        val corrupt = encrypted.copyOf().also { it[it.lastIndex] = (it.last().toInt() xor 0x80).toByte() }
        assertDecryptionFailure { FindHubCrypto.decryptOwnerKey(sharedKey, corrupt) }
    }

    @Test
    fun parseVaultSharedKeysMultiEpochAbsentVsZeroDictArraysAndBadEntries() {
        val keyAbsent = ByteArray(32) { 0x01 }
        val keyEpoch0 = ByteArray(32) { 0x02 }
        val keyEpoch3 = ByteArray(32) { 0x03 }
        val keyEpoch3Later = ByteArray(32) { 0x04 }

        fun toArrayJson(bytes: ByteArray) = bytes.joinToString(",", "[", "]") { (it.toInt() and 0xFF).toString() }
        fun toDictJson(bytes: ByteArray) = bytes.indices.joinToString(",", "{", "}") { i ->
            "\"$i\":${bytes[i].toInt() and 0xFF}"
        }

        // Absent epoch loses to explicit epoch: 0; epoch 3 beats 0; later index breaks ties.
        val multiJson = """
            {
              "finder_hw": [
                {"key": ${toArrayJson(keyAbsent)}},
                {"epoch": 0, "key": ${toDictJson(keyEpoch0)}},
                {"epoch": 3, "key": ${toArrayJson(keyEpoch3)}},
                {"epoch": 9, "key": [1, 2, 3]},
                {"epoch": 10, "key": {"0": 1, "2": 3}},
                {"epoch": 3, "key": ${toDictJson(keyEpoch3Later)}},
                "not-an-object"
              ]
            }
        """.trimIndent()
        assertArrayEquals(keyEpoch3Later, FindHubCrypto.parseVaultSharedKeys(multiJson))

        // Explicit epoch 0 beats absent epoch even when absent epoch appears later.
        val absentVsZeroJson = """
            {
              "finder_hw": [
                {"epoch": 0, "key": ${toArrayJson(keyEpoch0)}},
                {"key": ${toArrayJson(keyAbsent)}}
              ]
            }
        """.trimIndent()
        assertArrayEquals(keyEpoch0, FindHubCrypto.parseVaultSharedKeys(absentVsZeroJson))

        // Bad key length only -> DECRYPTION_ERROR.
        val badLengthJson = """{"finder_hw": [{"epoch": 1, "key": [1, 2, 3, 4]}]}"""
        assertDecryptionFailure { FindHubCrypto.parseVaultSharedKeys(badLengthJson) }

        // Malformed JSON / missing finder_hw -> DECRYPTION_ERROR.
        assertDecryptionFailure { FindHubCrypto.parseVaultSharedKeys("{not-json") }
        assertDecryptionFailure { FindHubCrypto.parseVaultSharedKeys("""{"other": []}""") }
    }

    @Test
    fun rxToRyRejectsOutOfRangeCoordinates() {
        val fieldP = CustomNamedCurves.getByName("secp160r1").curve.field.characteristic
        assertDecryptionFailure { FindHubCrypto.rxToRy(BigInteger.ZERO) }
        assertDecryptionFailure { FindHubCrypto.rxToRy(BigInteger.ONE.negate()) }
        assertDecryptionFailure { FindHubCrypto.rxToRy(fieldP) }
        assertDecryptionFailure { FindHubCrypto.rxToRy(fieldP.add(BigInteger.ONE)) }
    }

    private fun assertDecryptionFailure(block: () -> Unit) {
        try {
            block()
            fail("Expected FindHubFailure(DECRYPTION_ERROR)")
        } catch (e: FindHubFailure) {
            assertEquals(FindHubFailureCode.DECRYPTION_ERROR, e.code)
        }
    }
}
