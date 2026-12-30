package dev.airsub.airsub

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The wrapping key is non-exportable. Only an app-specific 32-byte data
 * key crosses the Flutter channel, never the Android Keystore key. */
internal object DeviceKey {
    private const val STORE = "AndroidKeyStore"
    private const val ALIAS = "dev.airsub.storage.wrap.v1"
    private const val NONCE_SIZE = 12
    private const val KEY_SIZE = 32
    private const val TAG_BITS = 128
    private const val VERSION: Byte = 1
    private const val RECORD_SIZE = 1 + NONCE_SIZE + KEY_SIZE + TAG_BITS / 8

    @Synchronized
    private fun wrappingKey(create: Boolean): SecretKey {
        val store = KeyStore.getInstance(STORE).apply { load(null) }
        val existing = store.getKey(ALIAS, null)
        if (existing != null) return existing as SecretKey
        check(create && !store.containsAlias(ALIAS))
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .build()
        )
        return generator.generateKey()
    }

    fun apply(input: ByteArray, wrap: Boolean): ByteArray {
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            if (wrap) {
                require(input.size == KEY_SIZE)
                cipher.init(Cipher.ENCRYPT_MODE, wrappingKey(true))
                check(cipher.iv.size == NONCE_SIZE)
                cipher.updateAAD(ALIAS.toByteArray(Charsets.UTF_8))
                val body = cipher.doFinal(input)
                return byteArrayOf(VERSION) + cipher.iv + body
            }
            require(input.size == RECORD_SIZE && input[0] == VERSION)
            val parameters = GCMParameterSpec(TAG_BITS, input, 1, NONCE_SIZE)
            cipher.init(Cipher.DECRYPT_MODE, wrappingKey(false), parameters)
            cipher.updateAAD(ALIAS.toByteArray(Charsets.UTF_8))
            return cipher.doFinal(input, NONCE_SIZE + 1, input.size - NONCE_SIZE - 1)
                .also { check(it.size == KEY_SIZE) }
        } catch (_: Exception) {
            // Never replace an unavailable wrapper during unlock.
            throw IllegalStateException("无法访问此安装的数据密钥")
        } finally {
            if (wrap) input.fill(0)
        }
    }
}
