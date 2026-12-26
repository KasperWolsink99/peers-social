package nl.kasperwolsink.peers.application.sync

/** Packet boundaries/order are preserved. Completion acknowledges submission only.
 * Implementations invalidate old callbacks on stop; the engine serializes callbacks with application actions.
 */
interface PeerTransport {
    /** Bind asynchronous callback invalidation to the engine/application action monitor. */
    fun bindCallbackMonitor(monitor: Any) = Unit
    var delegate: PeerTransportDelegate?
    fun start(context: ByteArray)
    fun stop()
    fun requestConnection(endpoint: String, context: ByteArray, completion: (Exception?) -> Unit)
    fun send(endpoint: String, data: ByteArray, completion: (Exception?) -> Unit)
    fun disconnect(endpoint: String)
}

enum class PeerConnectionState { CONNECTING, CONNECTED, REJECTED, DISCONNECTED }
enum class RadioService { ADVERTISING, DISCOVERY }
interface RefreshableTransport : PeerTransport {
    fun restart(service: RadioService)
}
interface PeerTransportDelegate {
    fun radioResult(service: RadioService, error: String?)
    fun radioChanged(reason: String)
    fun didFail(error: Exception)
    fun didFind(endpoint: String, context: ByteArray)
    fun didLose(endpoint: String)
    fun didRequestConnection(endpoint: String, context: ByteArray, respond: (Boolean) -> Unit)
    fun shouldAcceptVerification(endpoint: String): Boolean
    fun didReceive(endpoint: String, data: ByteArray)
    fun didChange(endpoint: String, state: PeerConnectionState)
}

class DisabledPeerTransport : PeerTransport {
    override var delegate: PeerTransportDelegate? = null
    override fun start(context: ByteArray) = Unit
    override fun stop() = Unit
    override fun disconnect(endpoint: String) = Unit
    override fun requestConnection(endpoint: String, context: ByteArray, completion: (Exception?) -> Unit) =
        completion(IllegalStateException("Peer transport is disabled."))
    override fun send(endpoint: String, data: ByteArray, completion: (Exception?) -> Unit) =
        completion(IllegalStateException("Peer transport is disabled."))
}

enum class PeerStatus(val value: String) {
    AVAILABLE("available"), REQUESTING("requesting"), AUTHENTICATING("authenticating"),
    SYNCING("syncing"), CONNECTED("connected"), FAILED("failed"),
}
data class NearbyPeer(val endpointId: String, val profileId: String, val username: String,
                      val status: PeerStatus = PeerStatus.AVAILABLE, val error: String? = null)
data class IncomingNearbyRequest(val endpointId: String, val profileId: String, val username: String)
data class PeerState(val transportError: String? = null,
                     val radio: Map<RadioService, String> = emptyMap(),
                     val recent: Map<String, NearbyPeer> = emptyMap(), val events: List<String> = emptyList(),
                     val peers: List<NearbyPeer> = emptyList(), val incomingRequest: IncomingNearbyRequest? = null,
                     val error: String? = null, val lastSyncDates: Map<String, Long> = emptyMap())
