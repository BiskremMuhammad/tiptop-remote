package com.biskremer.tiptop.security

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import com.biskremer.tiptop.OpeningProblem
import com.biskremer.tiptop.engine.PlatformException
import com.biskremer.tiptop.engine.Storage
import java.io.File
import java.io.FileNotFoundException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The engine's small files, encrypted with a key that never leaves this device's security chip. */
class SealedStorage(private val folder: File) : Storage {
    init {
        folder.mkdirs()
        if (!Chip.store.containsAlias(NAME)) KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, Chip.NAME).run {
            init(
                KeyGenParameterSpec.Builder(NAME, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT).setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build(),
            )
            generateKey()
        }
    }

    private fun file(name: String) = AtomicFile(File(folder, name))
    private fun cipher(mode: Int, name: String, nonce: ByteArray? = null) = Cipher.getInstance("AES/GCM/NoPadding").apply {
        val key = Chip.store.getKey(NAME, null) as SecretKey
        if (nonce == null) init(mode, key) else init(mode, key, GCMParameterSpec(128, nonce))
        updateAAD(name.toByteArray())   // so that one file can't stand in for another
    }

    /** Null if it was never saved. Fails if it exists but can't be read, so that nothing is quietly forgotten. */
    override fun load(name: String): ByteArray? = try {
        val sealed = file(name).readFully()
        cipher(Cipher.DECRYPT_MODE, name, sealed.copyOf(NONCE)).doFinal(sealed, NONCE, sealed.size - NONCE)
    } catch (_: FileNotFoundException) { null } catch (error: Exception) { throw OpeningProblem.Failed.thrown("$name can’t be read: ${error.message}") }

    /** Returns only once it is on disk. */
    override fun save(name: String, bytes: ByteArray) {
        val file = file(name)
        try {
            val cipher = cipher(Cipher.ENCRYPT_MODE, name)
            val out = file.startWrite()
            try { out.write(cipher.iv + cipher.doFinal(bytes)); file.finishWrite(out) } catch (error: Exception) { file.failWrite(out); throw error }
        } catch (error: Exception) { throw OpeningProblem.NotSaved.thrown("$name can’t be saved: ${error.message}") }
    }

    /** Fine if there is none. AtomicFile says nothing when it can't delete, and what is left would be read again. */
    override fun remove(name: String) {
        val file = file(name)
        file.delete()
        val left = listOf(name, "$name.new", "$name.bak").map { File(folder, it) }.filter { it.exists() }
        if (left.isNotEmpty()) throw OpeningProblem.NotSaved.thrown("$name can’t be deleted")
    }

    private companion object { const val NAME = "storage"; const val NONCE = 12 }
}
