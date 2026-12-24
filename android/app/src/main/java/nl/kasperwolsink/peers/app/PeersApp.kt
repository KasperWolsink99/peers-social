package nl.kasperwolsink.peers.app

import android.app.Application
import android.content.Intent
import nl.kasperwolsink.peers.application.api.PeersApplication

class PeersApp : Application() {
    private var runtime: AppRuntime? = null

    @Synchronized
    fun start(intent: Intent): PeersApplication {
        // Retain composition across activity recreation; each test force-stops the process.
        val active = runtime ?: VariantComposition.create(this, intent).also { runtime = it }
        return active.application
    }
}

class AppRuntime(val application: PeersApplication, val adapter: AutoCloseable? = null) : AutoCloseable {
    override fun close() {
        adapter?.close()
        application.close()
    }
}
