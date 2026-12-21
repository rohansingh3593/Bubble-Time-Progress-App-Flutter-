package com.example.momentum

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class CloudSyncCredentialStore(context: Context) : MethodChannel.MethodCallHandler {
    private val credentialFile = File(context.noBackupFilesDir, "cloud-sync-credential.v1")
    private val file = AtomicFile(credentialFile)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "read" -> result.success(read())
                "write" -> {
                    val credential = requireNotNull(call.arguments as? String)
                    write(credential)
                    result.success(null)
                }
                "clear" -> {
                    file.delete()
                    val keys = keyStore()
                    keys.deleteEntry(KEY_ALIAS)
                    check(!keys.containsAlias(KEY_ALIAS))
                    check(!credentialFile.exists())
                    check(!File(credentialFile.path + ".bak").exists())
                    check(!File(credentialFile.path + ".new").exists())
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("credential_storage_error", "Could not access secure sync storage.", null)
        }
    }

    private fun read(): String? {
        val data = try {
            file.readFully()
        } catch (_: FileNotFoundException) {
            return null
        }
        val key = checkNotNull(keyStore().getKey(KEY_ALIAS, null) as? SecretKey)
        require(data.size > IV_SIZE)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, data, 0, IV_SIZE))
        return cipher.doFinal(data, IV_SIZE, data.size - IV_SIZE).decodeToString()
    }

    private fun write(credential: String) {
        val key = keyStore().getKey(KEY_ALIAS, null) as? SecretKey ?: createKey()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        require(cipher.iv.size == IV_SIZE)
        val encrypted = cipher.iv + cipher.doFinal(credential.encodeToByteArray())
        val stream = file.startWrite()
        try {
            stream.write(encrypted)
            stream.fd.sync()
            file.finishWrite(stream)
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
        check(file.readFully().contentEquals(encrypted))
    }

    private fun createKey(): SecretKey {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    private fun keyStore(): KeyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }

    private companion object {
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val KEY_ALIAS = "momentum_cloud_sync_credential_v1"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_SIZE = 12
        const val TAG_BITS = 128
    }
}
