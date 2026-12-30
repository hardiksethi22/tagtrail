package com.tagtrail.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.system.Os
import com.tagtrail.findhub.CredentialPersistence
import com.tagtrail.findhub.FindHubCredentialBundle
import com.tagtrail.findhub.FindHubFailure
import com.tagtrail.findhub.FindHubFailureCode
import kotlinx.serialization.json.Json
import java.io.File
import java.io.FileOutputStream
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Encrypts the Find Hub credential bundle in `noBackupFilesDir` using an
 * Android Keystore AES-256-GCM master key with atomic temp-file rename and `0600` POSIX perms.
 */
class EncryptedCredentialStore(
    context: Context,
    private val fileName: String = FILE_NAME,
    private val keyAlias: String = KEY_ALIAS,
) : CredentialPersistence {
    private val appContext = context.applicationContext
    private val targetFile = File(appContext.noBackupFilesDir, fileName)
    private val json = Json { ignoreUnknownKeys = true }

    @Synchronized
    override fun load(): FindHubCredentialBundle? {
        if (!targetFile.exists()) return null
        return try {
            val blob = targetFile.readBytes()
            if (blob.size < 2 + IV_LENGTH + TAG_BYTES || blob[0] != FORMAT_VERSION) {
                throw FindHubFailure(FindHubFailureCode.CREDENTIALS_LOCKED, message = "Unrecognized credential blob format")
            }
            val ivLen = blob[1].toInt() and 0xFF
            if (ivLen != IV_LENGTH || blob.size < 2 + ivLen + TAG_BYTES) {
                throw FindHubFailure(FindHubFailureCode.CREDENTIALS_LOCKED, message = "Corrupted credential IV")
            }
            val iv = blob.copyOfRange(2, 2 + ivLen)
            val ciphertext = blob.copyOfRange(2 + ivLen, blob.size)
            val key = getOrCreateMasterKey(createIfMissing = false)
                ?: throw FindHubFailure(FindHubFailureCode.CREDENTIALS_LOCKED, message = "Credential master key unavailable")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, iv))
            val plaintext = cipher.doFinal(ciphertext)
            json.decodeFromString(FindHubCredentialBundle.serializer(), plaintext.toString(Charsets.UTF_8))
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.CREDENTIALS_LOCKED, message = "Unable to unlock stored credentials", cause = e)
        }
    }

    @Synchronized
    override fun save(bundle: FindHubCredentialBundle) {
        try {
            val dir = targetFile.parentFile ?: appContext.noBackupFilesDir
            if (!dir.exists() && !dir.mkdirs()) {
                throw IllegalStateException("Failed to create credential directory")
            }
            runCatching { Os.chmod(dir.absolutePath, 0x1C0) } // 0700

            val key = getOrCreateMasterKey(createIfMissing = true)
                ?: throw FindHubFailure(FindHubFailureCode.CREDENTIALS_LOCKED, message = "Unable to initialize credential key")
            val plaintext = json.encodeToString(FindHubCredentialBundle.serializer(), bundle).toByteArray(Charsets.UTF_8)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            val ciphertext = cipher.doFinal(plaintext)

            val tempFile = File(dir, "$fileName.tmp")
            FileOutputStream(tempFile).use { fos ->
                fos.write(FORMAT_VERSION.toInt())
                fos.write(iv.size)
                fos.write(iv)
                fos.write(ciphertext)
                fos.fd.sync()
            }
            runCatching { Os.chmod(tempFile.absolutePath, 0x180) } // 0600
            if (!tempFile.renameTo(targetFile)) {
                tempFile.copyTo(targetFile, overwrite = true)
                tempFile.delete()
            }
            runCatching { Os.chmod(targetFile.absolutePath, 0x180) } // 0600
        } catch (e: FindHubFailure) {
            throw e
        } catch (e: Exception) {
            throw FindHubFailure(FindHubFailureCode.INTERNAL_ERROR, message = "Failed to persist credentials", cause = e)
        }
    }

    @Synchronized
    override fun clear() {
        runCatching {
            val dir = targetFile.parentFile ?: appContext.noBackupFilesDir
            File(dir, "$fileName.tmp").delete()
            if (targetFile.exists()) targetFile.delete()
        }
        runCatching {
            val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            if (ks.containsAlias(keyAlias)) {
                ks.deleteEntry(keyAlias)
            }
        }
    }

    @Synchronized
    fun hasCredentials(): Boolean = targetFile.exists() && targetFile.length() > 0L

    private fun getOrCreateMasterKey(createIfMissing: Boolean): SecretKey? {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = ks.getKey(keyAlias, null) as? SecretKey
        if (existing != null) return existing
        if (!createIfMissing) return null

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "tagtrail_findhub_creds_v1"
        private const val FILE_NAME = "findhub_credentials.bin"
        private const val FORMAT_VERSION: Byte = 1
        private const val IV_LENGTH = 12
        private const val TAG_BYTES = 16
        private const val TAG_BITS = 128
    }
}
