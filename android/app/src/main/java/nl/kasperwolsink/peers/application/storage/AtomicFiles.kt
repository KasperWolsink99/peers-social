package nl.kasperwolsink.peers.application.storage

import android.util.AtomicFile
import java.io.File
import java.io.FileNotFoundException
import java.nio.file.Files

internal fun writeAtomic(file: File, bytes: ByteArray) {
    check(file.parentFile!!.isDirectory || file.parentFile!!.mkdirs()) { "Could not create storage directory." }
    val atomic = AtomicFile(file)
    val stream = atomic.startWrite()
    try {
        stream.write(bytes)
        atomic.finishWrite(stream)
    } catch (error: Exception) {
        atomic.failWrite(stream)
        throw error
    }
}

internal fun readAtomic(file: File): ByteArray? {
    val atomic = AtomicFile(file)
    return try {
        // Read first so AtomicFile can recover a backup from an interrupted write.
        atomic.readFully()
    } catch (error: FileNotFoundException) {
        // An inaccessible file is a storage failure, not a missing identity.
        val backup = File(file.path + ".bak")
        if (Files.notExists(file.toPath()) && Files.notExists(backup.toPath())) null
        else throw error
    }
}
