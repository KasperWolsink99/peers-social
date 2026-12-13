package nl.kasperwolsink.peers.application.sync

import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

fun interface ScheduledTask { fun invalidate() }
interface SyncScheduler : AutoCloseable {
    fun schedule(delaySeconds: Double, action: () -> Unit): ScheduledTask
    override fun close() = Unit
}
class ExecutorSyncScheduler : SyncScheduler {
    private val executor = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "PeersSyncScheduler").apply { isDaemon = true }
    }
    override fun schedule(delaySeconds: Double, action: () -> Unit): ScheduledTask {
        require(delaySeconds.isFinite() && delaySeconds > 0)
        val task = executor.schedule({ action() }, (delaySeconds * 1_000_000_000).toLong(), TimeUnit.NANOSECONDS)
        return ScheduledTask { task.cancel(false) }
    }
    override fun close() { executor.shutdownNow() }
}
data class SyncTiming(val debounce: Double = 5.0, val maximumWait: Double = 30.0, val fallback: Double = 900.0,
                      val inactivity: Double = 30.0) {
    init { require(listOf(debounce, maximumWait, fallback, inactivity).all { it.isFinite() && it > 0 }) }
}
enum class SyncReason(val value: String) {
    LOCAL_DATA_CHANGED("localDataChanged"), MANUAL("manual"), PEER_CONNECTED("peerConnected"), PERIODIC("periodic"),
}
interface SyncMetadataStore {
    fun lastSyncDate(profileId: String): Long?
    fun setLastSyncDate(profileId: String, date: Long)
}
