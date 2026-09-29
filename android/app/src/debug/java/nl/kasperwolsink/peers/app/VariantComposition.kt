package nl.kasperwolsink.peers.app

import android.content.Context
import android.content.Intent
import java.io.File
import java.util.UUID
import nl.kasperwolsink.peers.app.development.TestHTTPRouter
import nl.kasperwolsink.peers.app.development.TestHTTPServer
import nl.kasperwolsink.peers.application.domain.PrivateKeyStore
import nl.kasperwolsink.peers.application.storage.readAtomic
import nl.kasperwolsink.peers.application.storage.writeAtomic

internal object VariantComposition {
    fun create(context: Context, intent: Intent): AppRuntime {
        if (!intent.getBooleanExtra("PEERS_TEST_MODE", false)) return AppRuntime(AppComposition.production(context))
        val port = intent.getIntExtra("PEERS_TEST_HTTP_PORT", 8765)
        require(port in 1..65535) { "PEERS_TEST_HTTP_PORT must be 1...65535" }
        // A caller can reuse a UUID namespace for an explicit restart test, never a filesystem path.
        val namespace = intent.getStringExtra("PEERS_TEST_NAMESPACE") ?: UUID.randomUUID().toString()
        require(UUID.fromString(namespace).toString() == namespace) { "Test namespace must be a canonical UUID." }
        val directory = File(context.noBackupFilesDir, "PeersHTTPTests/$namespace")
        val application = AppComposition.create(directory, object : PrivateKeyStore {
            override fun load(): ByteArray? = readAtomic(File(directory, "identity.key"))
            override fun save(seed: ByteArray) = writeAtomic(File(directory, "identity.key"), seed)
        })
        try {
            val server = TestHTTPServer(port, TestHTTPRouter(application, UUID.randomUUID().toString()))
            server.start()
            return AppRuntime(application, server)
        } catch (error: Exception) {
            application.close()
            throw error
        }
    }
}
