package nl.kasperwolsink.peers.application.storage

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import nl.kasperwolsink.peers.application.domain.PrivateKeyStore

/** Ed25519 seed encrypted with a non-exportable Android Keystore AES key. */
class KeystorePrivateKeyStore(private val file: File, private val alias: String) : PrivateKeyStore {
    private fun existingKey(): SecretKey? = KeyStore.getInstance("AndroidKeyStore").run {
        load(null)
        getKey(alias, null) as? SecretKey
    }

    override fun load(): ByteArray? {
        val encrypted = readAtomic(file) ?: return null
        require(encrypted.size >= 12 + 16) { "Invalid encrypted identity." }
        val key = checkNotNull(existingKey()) { "The identity encryption key is unavailable." }
        return Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, encrypted.copyOfRange(0, 12)))
            doFinal(encrypted.copyOfRange(12, encrypted.size))
        }
    }

    override fun save(seed: ByteArray) {
        require(seed.size == 32)
        val key = existingKey() ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build())
            generateKey()
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        check(cipher.iv.size == 12)
        writeAtomic(file, cipher.iv + cipher.doFinal(seed))
    }
}
