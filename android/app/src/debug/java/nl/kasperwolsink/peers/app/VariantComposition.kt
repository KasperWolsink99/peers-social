package nl.kasperwolsink.peers.app

import android.content.Context
import android.content.Intent
import nl.kasperwolsink.peers.app.development.SocketTestTransport
import nl.kasperwolsink.peers.application.sync.*
import nl.kasperwolsink.peers.application.api.InteractionRepository
import java.io.File
import java.util.UUID
import nl.kasperwolsink.peers.app.development.TestHTTPRouter
import nl.kasperwolsink.peers.app.development.TestHTTPServer
import nl.kasperwolsink.peers.application.domain.Comment
import nl.kasperwolsink.peers.application.domain.PrivateKeyStore
import nl.kasperwolsink.peers.application.storage.readAtomic
import nl.kasperwolsink.peers.application.storage.writeAtomic

internal object VariantComposition {
    fun isTestMode(intent: Intent): Boolean = intent.getBooleanExtra("PEERS_TEST_MODE", false)
    fun create(context: Context, intent: Intent): AppRuntime {
        if (!intent.getBooleanExtra("PEERS_TEST_MODE", false)) return AppRuntime(AppComposition.production(context))
        val port = intent.getIntExtra("PEERS_TEST_HTTP_PORT", 8765)
        require(port in 1..65535) { "PEERS_TEST_HTTP_PORT must be 1...65535" }
        // A caller can reuse a UUID namespace for an explicit restart test, never a filesystem path.
        val namespace = intent.getStringExtra("PEERS_TEST_NAMESPACE") ?: UUID.randomUUID().toString()
        require(UUID.fromString(namespace).toString() == namespace) { "Test namespace must be a canonical UUID." }
        val directory = File(context.noBackupFilesDir, "PeersHTTPTests/$namespace")
        val relayKeys = listOf("PEERS_TEST_RELAY_HOST", "PEERS_TEST_RELAY_PORT", "PEERS_TEST_RELAY_TOKEN", "PEERS_TEST_ENDPOINT")
        val relay = relayKeys.map { intent.getStringExtra(it) }
        require(relay.all { it == null } || relay.all { !it.isNullOrEmpty() }) { "Complete relay configuration is required." }
        val transport = if (relay.all { it == null }) DisabledPeerTransport() else {
            val relayPort = relay[1]!!.toInt().also { require(it in 1..65535) }
            require(relay[2]!!.length <= 256 && relay[3]!!.length <= 256)
            SocketTestTransport(relay[0]!!, relayPort, relay[2]!!, relay[3]!!)
        }
        fun interval(key: String, default: Double) = intent.getStringExtra(key)?.toDouble()?.also {
            require(it.isFinite() && it > 0) { "$key must be finite and positive." }
        } ?: default
        val timing = SyncTiming(interval("PEERS_TEST_SYNC_DEBOUNCE", 5.0),
            interval("PEERS_TEST_SYNC_MAXIMUM_WAIT", 30.0), interval("PEERS_TEST_SYNC_FALLBACK", 900.0),
            interval("PEERS_TEST_SYNC_INACTIVITY", 30.0))
        // The isolated marker also lets a scenario fail the first read after a restart.
        val failure = File(directory, "fail-next-feed-read")
        val application = AppComposition.create(directory, object : PrivateKeyStore {
            override fun load(): ByteArray? = readAtomic(File(directory, "identity.key"))
            override fun save(seed: ByteArray) = writeAtomic(File(directory, "identity.key"), seed)
        }, transport = transport, timing = timing) { repository ->
            object : InteractionRepository by repository {
                override fun loadComments(postId: UUID?): List<Comment> {
                    if (postId != null && failure.exists() && failure.delete()) {
                        throw java.io.IOException("Injected feed read failure")
                    }
                    return repository.loadComments(postId)
                }
            }
        }
        try {
            val router = TestHTTPRouter(application, UUID.randomUUID().toString(), failure,
                if (transport is SocketTestTransport) "socket" else "disabled") {
                check(directory.deleteRecursively()) { "Could not clear test storage." }
            }
            val server = TestHTTPServer(port, router)
            server.start()
            return AppRuntime(application, server)
        } catch (error: Exception) {
            application.close()
            throw error
        }
    }
}
