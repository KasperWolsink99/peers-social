package nl.kasperwolsink.peers.app

import android.content.Context
import java.io.File
import nl.kasperwolsink.peers.application.api.PeersApplication
import nl.kasperwolsink.peers.application.api.InteractionRepository
import nl.kasperwolsink.peers.application.domain.IdentityService
import nl.kasperwolsink.peers.application.domain.PrivateKeyStore
import nl.kasperwolsink.peers.application.storage.KeystorePrivateKeyStore
import nl.kasperwolsink.peers.application.storage.SQLiteRepositories
import nl.kasperwolsink.peers.application.sync.*

object AppComposition {
    fun production(context: Context): PeersApplication {
        val directory = File(context.noBackupFilesDir, "Peers")
        return create(directory, KeystorePrivateKeyStore(File(directory, "identity.enc"), "peers.identity.v1"),
            transport = NearbyPeerTransport(context))
    }
    fun create(directory: File, keyStore: PrivateKeyStore,
               transport: PeerTransport = DisabledPeerTransport(),
               scheduler: SyncScheduler = ExecutorSyncScheduler(), timing: SyncTiming = SyncTiming(),
               decorateInteractions: (InteractionRepository) -> InteractionRepository = { it }) = PeersApplication(
        IdentityService(keyStore), makeRepositories = { SQLiteRepositories.open(directory, decorateInteractions) },
        transport = transport, scheduler = scheduler, timing = timing)
}
