package nl.kasperwolsink.peers.application.sync

import java.io.ByteArrayOutputStream
import java.security.SecureRandom
import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import nl.kasperwolsink.peers.application.api.ApplicationClock
import nl.kasperwolsink.peers.application.domain.*

interface SyncCallbacks {
    fun isExistingConnection(profileId: String): Boolean
    fun establishConnection(profile: Profile, local: ProfileConnection, remote: ProfileConnection): Boolean
    fun inventory(scope: InventoryScope): SyncInventory?
    fun graph(inventory: SyncInventory): SyncGraph?
    fun applyGraph(graph: SyncGraph): Boolean
    fun bundle(recipientId: String, inventory: SyncInventory): SyncBundle?
    fun applyBundle(bundle: SyncBundle): Boolean
}

/** Application actions, callbacks and timers share one monitor.
 * Transport implementations may deliver on any thread, but must preserve per-link ordering.
 */
class SyncEngine(
    private val transport: PeerTransport, private val clock: ApplicationClock,
    private val scheduler: SyncScheduler, private val metadata: SyncMetadataStore,
    private val callbacks: SyncCallbacks, private val lock: Any,
    private val timing: SyncTiming = SyncTiming(),
) : PeerTransportDelegate, AutoCloseable {
    companion object { const val PROTOCOL_VERSION = 1; private const val CHUNK_SIZE = 20_000 }
    private val mutableState = MutableStateFlow(PeerState())
    val state: StateFlow<PeerState> = mutableState.asStateFlow()
    var didStartSync: ((String, SyncReason) -> Unit)? = null
    var didCompleteSync: ((String, Boolean) -> Unit)? = null
    private var profile: Profile? = null
    private var identity: SigningIdentity? = null
    private var generation = 0L
    private val sessions = mutableMapOf<String, Session>()
    private val pendingApprovals = mutableMapOf<String, (Boolean) -> Unit>()
    private val discovered = mutableSetOf<String>()
    private val endpointPeers = linkedMapOf<String, NearbyPeer>()
    private val transfers = mutableMapOf<String, MutableMap<UUID, IncomingTransfer>>()
    private val fallbackTimers = mutableMapOf<String, ScheduledTask>()
    private var debounceTimer: ScheduledTask? = null
    private var maximumWaitTimer: ScheduledTask? = null
    private val changedEndpoints = mutableSetOf<String>()

    init { transport.bindCallbackMonitor(lock); transport.delegate = this }

    private enum class Awaiting { GRAPH_RESPONSE, GRAPH_COMPLETE, CONTENT_INVENTORY, INVENTORY_REPLY, CONTENT, BUNDLE, COMPLETION }

    private class Session(var expectedProfileId: String?) {
        var localChallenge: ByteArray? = null
        var remoteProfile: Profile? = null
        var localConnection: ProfileConnection? = null
        var remoteConnection: ProfileConnection? = null
        var authenticated = false
        var syncId: UUID? = null
        var awaiting: Awaiting? = null
        var peerInventory: SyncInventory? = null
        var followUpReason: SyncReason? = null
        fun busy() = syncId != null
    }
    private class IncomingTransfer(val count: Int) { val chunks = mutableMapOf<Int, ByteArray>() }
    private fun announcement(): ByteArray = checkNotNull(profile).let {
        SyncCodec.encodeAnnouncement(Announcement(it.username, it.id, PROTOCOL_VERSION))
    }
    // Keep endpoint aliases internally, but publish one routable peer per identity.
    private fun publishPeers() {
        val peers = endpointPeers.values.groupBy { it.profileId }.values.map { candidates ->
            candidates.lastOrNull { it.endpointId in sessions || it.endpointId in pendingApprovals }
                ?: candidates.last()
        }
        mutableState.value = mutableState.value.copy(peers = peers)
    }
    private fun rememberPeer(peer: NearbyPeer) {
        endpointPeers.remove(peer.endpointId)
        endpointPeers[peer.endpointId] = peer
        publishPeers()
    }
    private fun removePeer(endpoint: String) { endpointPeers.remove(endpoint); publishPeers() }
    private fun updatePeer(endpoint: String, status: PeerStatus, error: String? = null) {
        endpointPeers[endpoint]?.let { endpointPeers[endpoint] = it.copy(status = status, error = error) }
        publishPeers()
    }
    private fun peer(endpoint: String) = endpointPeers[endpoint]
    private fun setError(message: String) { mutableState.value = mutableState.value.copy(error = message) }

    fun start(profile: Profile, identity: SigningIdentity): Unit = synchronized(lock) {
        stopInternal()
        require(identity.profileId == profile.id && verifyProfile(profile))
        this.profile = profile
        this.identity = identity
        try { transport.start(announcement()) } catch (failure: Exception) { setError(failure.message ?: "Could not start peer transport.") }
    }
    fun updateCurrentProfile(profile: Profile): Unit = synchronized(lock) { this.profile = profile }
    fun stop(): Unit = synchronized(lock) { stopInternal() }
    private fun stopInternal() {
        generation++
        profile = null
        identity = null
        val handlers = pendingApprovals.values.toList()
        pendingApprovals.clear()
        sessions.clear()
        discovered.clear()
        endpointPeers.clear()
        transfers.clear()
        fallbackTimers.values.forEach { it.invalidate() }
        fallbackTimers.clear()
        cancelDebounce()
        mutableState.value = PeerState(lastSyncDates = mutableState.value.lastSyncDates)
        handlers.forEach { it(false) }
        transport.stop()
    }
    override fun close(): Unit = synchronized(lock) { stopInternal(); transport.delegate = null; scheduler.close() }

    fun lastSyncDate(profileId: String): Long? = synchronized(lock) {
        mutableState.value.lastSyncDates[profileId] ?: metadata.lastSyncDate(profileId)
    }
    fun requestConnection(endpoint: String): Unit = synchronized(lock) {
        peer(endpoint)?.let { requested ->
            mutableState.value.peers.firstOrNull { it.profileId == requested.profileId }?.let { connect(it) }
        }
    }
    private fun connect(peer: NearbyPeer) {
        val local = profile ?: return
        if (peer.profileId == local.id) return
        val active = sessions.entries.firstOrNull { it.value.expectedProfileId == peer.profileId }
        if (active != null) {
            if (active.value.authenticated) beginSync(active.key, SyncReason.MANUAL)
            return
        }
        if (pendingApprovals.keys.any { endpointPeers[it]?.profileId == peer.profileId }) return
        fallbackTimers.remove(peer.endpointId)?.invalidate()
        updatePeer(peer.endpointId, PeerStatus.REQUESTING)
        val session = Session(peer.profileId)
        sessions[peer.endpointId] = session
        publishPeers()
        try {
            transport.requestConnection(peer.endpointId, announcement()) { failure -> synchronized(lock) {
                if (failure != null && sessions[peer.endpointId] === session) fail(peer.endpointId, failure.message ?: "Connection failed.")
            } }
        } catch (failure: Exception) { fail(peer.endpointId, failure.message ?: "Connection failed.") }
    }
    fun respondToIncomingRequest(accept: Boolean): Unit = synchronized(lock) {
        val request = mutableState.value.incomingRequest ?: return@synchronized
        val handler = pendingApprovals.remove(request.endpointId) ?: return@synchronized
        mutableState.value = mutableState.value.copy(incomingRequest = null)
        if (accept) {
            sessions[request.endpointId] = Session(request.profileId)
            updatePeer(request.endpointId, PeerStatus.AUTHENTICATING)
        }
        publishPeers()
        handler(accept)
    }
    fun requestSync(reason: SyncReason = SyncReason.MANUAL): Unit = synchronized(lock) {
        if (reason == SyncReason.LOCAL_DATA_CHANGED) scheduleChanges(sessions.keys.toSet())
        else {
            if (reason == SyncReason.MANUAL) cancelDebounce()
            sessions.keys.toList().forEach { beginSync(it, reason) }
        }
    }
    private fun schedule(delay: Double, action: () -> Unit): ScheduledTask {
        val epoch = generation
        var active = true
        val task = scheduler.schedule(delay) { synchronized(lock) {
            if (active && generation == epoch && profile != null) { active = false; action() }
        } }
        return ScheduledTask { synchronized(lock) { active = false; task.invalidate() } }
    }
    private fun scheduleChanges(endpoints: Set<String>) {
        if (endpoints.isEmpty()) return
        changedEndpoints.addAll(endpoints)
        debounceTimer?.invalidate()
        debounceTimer = schedule(timing.debounce, ::flushChanges)
        if (maximumWaitTimer == null) maximumWaitTimer = schedule(timing.maximumWait, ::flushChanges)
    }
    private fun cancelDebounce() {
        debounceTimer?.invalidate(); maximumWaitTimer?.invalidate()
        debounceTimer = null; maximumWaitTimer = null; changedEndpoints.clear()
    }
    private fun flushChanges() {
        val endpoints = changedEndpoints.toList()
        cancelDebounce()
        endpoints.forEach { beginSync(it, SyncReason.LOCAL_DATA_CHANGED) }
    }
    private fun send(endpoint: String, message: WireMessage) {
        val session = sessions[endpoint] ?: return
        try {
            val data = SyncCodec.encodeMessage(message)
            val count = maxOf(1, (data.size + CHUNK_SIZE - 1) / CHUNK_SIZE)
            require(count <= 10_000) { "Sync message is too large." }
            val id = UUID.randomUUID()
            for (index in 0 until count) {
                if (sessions[endpoint] !== session) break
                val chunk = data.copyOfRange(index * CHUNK_SIZE, minOf((index + 1) * CHUNK_SIZE, data.size))
                transport.send(endpoint, SyncCodec.encodePacket(TransportPacket(id, index, count, chunk))) { failure -> synchronized(lock) {
                    if (failure != null && sessions[endpoint] === session) fail(endpoint, failure.message ?: "Could not send sync data.")
                } }
            }
        } catch (failure: Exception) { fail(endpoint, failure.message ?: "Could not send sync data.") }
    }
    private fun authenticate(endpoint: String) {
        val local = profile ?: return
        val session = sessions[endpoint] ?: return
        session.localChallenge = ByteArray(32).also { SecureRandom().nextBytes(it) }
        updatePeer(endpoint, PeerStatus.AUTHENTICATING)
        send(endpoint, WireMessage.Identity(local, checkNotNull(session.localChallenge)))
    }
    private fun receive(endpoint: String, message: WireMessage) {
        val local = profile ?: return
        val signer = identity ?: return
        val session = sessions[endpoint] ?: return
        val mayChangeData = message is WireMessage.Proof || message is WireMessage.Connection ||
            message is WireMessage.GraphResponse || message is WireMessage.GraphComplete || message is WireMessage.Content || message is WireMessage.Bundle
        val before = if (mayChangeData && sessions.keys.any { it != endpoint }) callbacks.inventory(InventoryScope.Local) else null
        try {
            when (message) {
                is WireMessage.Identity -> {
                    val remote = message.profile
                    if (remote.id == local.id || session.expectedProfileId?.let { it != remote.id } == true || !verifyProfile(remote)) {
                        fail(endpoint, "The nearby profile could not be verified."); return
                    }
                    session.remoteProfile = remote
                    session.expectedProfileId = remote.id
                    send(endpoint, WireMessage.Proof(signer.nearbyProof(message.challenge, remote.id)))
                }
                is WireMessage.Proof -> {
                    val remote = session.remoteProfile
                    val challenge = session.localChallenge
                    if (remote == null || challenge == null || !verifyNearbyProof(message.signature, challenge, local.id, remote)) {
                        fail(endpoint, "The nearby user did not prove ownership of their key."); return
                    }
                    val connection = signer.connection(remote.id)
                    session.localConnection = connection
                    send(endpoint, WireMessage.Connection(connection))
                    finishAuthentication(endpoint)
                }
                is WireMessage.Connection -> {
                    val remote = session.remoteProfile
                    val connection = message.connection
                    if (remote == null || connection.connectedProfileId != local.id || !connection.isConnected || !verifyConnection(connection, remote)) {
                        fail(endpoint, "The connection approval could not be verified."); return
                    }
                    session.remoteConnection = connection
                    finishAuthentication(endpoint)
                }
                is WireMessage.Inventory -> {
                    if (!session.authenticated) return
                    if (session.busy()) {
                        val remoteId = session.remoteProfile?.id ?: return
                        if (session.awaiting != Awaiting.GRAPH_RESPONSE || local.id <= remoteId) return
                    }
                    val graph = callbacks.graph(message.inventory)
                    val inventory = callbacks.inventory(InventoryScope.Graph)
                    if (graph == null || inventory == null) { fail(endpoint, "The nearby connection graph could not be prepared."); return }
                    session.syncId = message.id
                    session.awaiting = Awaiting.GRAPH_COMPLETE
                    updatePeer(endpoint, PeerStatus.SYNCING)
                    send(endpoint, WireMessage.GraphResponse(message.id, graph, inventory))
                }
                is WireMessage.GraphResponse -> {
                    if (session.syncId != message.id || session.awaiting != Awaiting.GRAPH_RESPONSE) return
                    if (!callbacks.applyGraph(message.graph)) { fail(endpoint, "The nearby connection graph could not be applied."); return }
                    val graph = callbacks.graph(message.inventory)
                    if (graph == null) { fail(endpoint, "The nearby connection graph could not be prepared."); return }
                    session.awaiting = Awaiting.CONTENT_INVENTORY
                    send(endpoint, WireMessage.GraphComplete(message.id, graph))
                }
                is WireMessage.GraphComplete -> {
                    if (session.syncId != message.id || session.awaiting != Awaiting.GRAPH_COMPLETE) return
                    if (!callbacks.applyGraph(message.graph)) { fail(endpoint, "The nearby connection graph could not be applied."); return }
                    val inventory = callbacks.inventory(InventoryScope.Content)
                    if (inventory == null) { fail(endpoint, "The content inventory could not be prepared."); return }
                    session.awaiting = Awaiting.INVENTORY_REPLY
                    send(endpoint, WireMessage.ContentInventory(message.id, inventory))
                }
                is WireMessage.ContentInventory -> {
                    if (session.syncId != message.id) return
                    when (session.awaiting) {
                        Awaiting.CONTENT_INVENTORY -> {
                            val inventory = callbacks.inventory(InventoryScope.Content)
                            if (inventory == null) { fail(endpoint, "The content inventory could not be prepared."); return }
                            session.peerInventory = message.inventory
                            session.awaiting = Awaiting.CONTENT
                            send(endpoint, WireMessage.ContentInventory(message.id, inventory))
                        }
                        Awaiting.INVENTORY_REPLY -> {
                            val recipient = session.remoteProfile?.id ?: return
                            val bundle = callbacks.bundle(recipient, message.inventory)
                            if (bundle == null) { fail(endpoint, "The nearby content could not be prepared."); return }
                            session.awaiting = Awaiting.BUNDLE
                            send(endpoint, WireMessage.Content(message.id, bundle))
                        }
                        else -> return
                    }
                }
                is WireMessage.Content -> {
                    if (session.syncId != message.id || session.awaiting != Awaiting.CONTENT) return
                    val recipient = session.remoteProfile?.id ?: return
                    val inventory = session.peerInventory ?: return
                    session.peerInventory = null
                    session.awaiting = Awaiting.COMPLETION
                    val succeeded = callbacks.applyBundle(message.bundle)
                    send(endpoint, WireMessage.Bundle(message.id, callbacks.bundle(recipient, inventory), succeeded))
                }
                is WireMessage.Bundle -> {
                    if (session.syncId != message.id || session.awaiting != Awaiting.BUNDLE) return
                    val remote = session.remoteProfile ?: return
                    val succeeded = message.requestSucceeded && message.bundle?.let { callbacks.applyBundle(it) } == true
                    session.syncId = null
                    session.awaiting = null
                    if (succeeded) { recordSync(remote.id); updatePeer(endpoint, PeerStatus.CONNECTED) }
                    else updatePeer(endpoint, PeerStatus.FAILED, "The sync data from the nearby device could not be applied.")
                    send(endpoint, WireMessage.Completed(message.id, succeeded))
                    finishSync(endpoint, succeeded)
                }
                is WireMessage.Completed -> {
                    if (session.syncId != message.id || session.awaiting != Awaiting.COMPLETION) return
                    session.syncId = null
                    session.awaiting = null
                    val remote = session.remoteProfile ?: return
                    if (message.succeeded) {
                        recordSync(remote.id)
                        updatePeer(endpoint, PeerStatus.CONNECTED)
                    } else updatePeer(endpoint, PeerStatus.FAILED, "The nearby device could not apply the sync.")
                    finishSync(endpoint, message.succeeded)
                }
            }
        } finally {
            if (before != null) {
                val after = callbacks.inventory(InventoryScope.Local)
                if (after != null && before != after) scheduleChanges(sessions.keys.filter { it != endpoint }.toSet())
            }
        }
    }
    private fun finishAuthentication(endpoint: String) {
        val session = sessions[endpoint] ?: return
        val local = profile ?: return
        val remote = session.remoteProfile ?: return
        val localConnection = session.localConnection ?: return
        val remoteConnection = session.remoteConnection ?: return
        if (session.authenticated) return
        if (!callbacks.establishConnection(remote, localConnection, remoteConnection)) { fail(endpoint, "Could not save the nearby connection."); return }
        session.authenticated = true
        updatePeer(endpoint, PeerStatus.CONNECTED)
        if (local.id < remote.id) beginSync(endpoint, SyncReason.PEER_CONNECTED)
    }
    private fun beginSync(endpoint: String, reason: SyncReason) {
        val session = sessions[endpoint] ?: return
        if (!session.authenticated) return
        if (session.busy()) {
            if (reason == SyncReason.MANUAL ||
                (reason == SyncReason.LOCAL_DATA_CHANGED && session.followUpReason != SyncReason.MANUAL)) session.followUpReason = reason
            return
        }
        val inventory = callbacks.inventory(InventoryScope.Graph)
        if (inventory == null) { scheduleFallback(endpoint); return }
        val id = UUID.randomUUID()
        session.syncId = id
        session.awaiting = Awaiting.GRAPH_RESPONSE
        updatePeer(endpoint, PeerStatus.SYNCING)
        didStartSync?.invoke(endpoint, reason)
        send(endpoint, WireMessage.Inventory(id, inventory))
    }
    private fun finishSync(endpoint: String, succeeded: Boolean) {
        didCompleteSync?.invoke(endpoint, succeeded)
        scheduleFallback(endpoint)
        val session = sessions[endpoint] ?: return
        val reason = session.followUpReason ?: return
        session.followUpReason = null
        beginSync(endpoint, reason)
    }
    private fun recordSync(profileId: String) {
        val date = clock.now()
        metadata.setLastSyncDate(profileId, date)
        mutableState.value = mutableState.value.copy(lastSyncDates = mutableState.value.lastSyncDates + (profileId to date))
    }
    private fun scheduleFallback(endpoint: String) {
        fallbackTimers.remove(endpoint)?.invalidate()
        val local = profile ?: return
        val remote = sessions[endpoint]?.remoteProfile ?: return
        if (local.id < remote.id) fallbackTimers[endpoint] = schedule(timing.fallback) { beginSync(endpoint, SyncReason.PERIODIC) }
    }
    private fun clearApproval(endpoint: String) {
        val handler = pendingApprovals.remove(endpoint)
        if (mutableState.value.incomingRequest?.endpointId == endpoint) mutableState.value = mutableState.value.copy(incomingRequest = null)
        publishPeers()
        handler?.invoke(false)
    }
    private fun fail(endpoint: String, message: String) {
        sessions.remove(endpoint); transfers.remove(endpoint)
        fallbackTimers.remove(endpoint)?.invalidate()
        if (endpoint !in discovered) removePeer(endpoint) else updatePeer(endpoint, PeerStatus.FAILED, message)
        setError(message)
        transport.disconnect(endpoint)
    }

    override fun didFail(error: Exception): Unit = synchronized(lock) {
        if (profile != null) setError(error.message ?: "Peer transport failed.")
    }
    override fun didFind(endpoint: String, context: ByteArray): Unit = synchronized(lock) {
        val local = profile ?: return@synchronized
        val announcement = runCatching { SyncCodec.decodeAnnouncement(context) }.getOrNull() ?: return@synchronized
        if (announcement.protocolVersion != PROTOCOL_VERSION || announcement.profileId == local.id) return@synchronized
        discovered.add(endpoint)
        val found = peer(endpoint)?.takeIf { it.profileId == announcement.profileId }?.copy(username = announcement.username)
            ?: NearbyPeer(endpoint, announcement.profileId, announcement.username)
        rememberPeer(found)
        if (callbacks.isExistingConnection(found.profileId) && local.id < found.profileId &&
            sessions.values.none { it.expectedProfileId == found.profileId }) connect(found)
    }
    override fun didLose(endpoint: String): Unit = synchronized(lock) {
        discovered.remove(endpoint)
        if (endpoint !in sessions && endpoint !in pendingApprovals) {
            fallbackTimers.remove(endpoint)?.invalidate()
            removePeer(endpoint)
        }
    }
    override fun didRequestConnection(endpoint: String, context: ByteArray, respond: (Boolean) -> Unit): Unit = synchronized(lock) {
        val local = profile
        val announcement = runCatching { SyncCodec.decodeAnnouncement(context) }.getOrNull()
        if (local == null || mutableState.value.incomingRequest != null || announcement == null ||
            announcement.protocolVersion != PROTOCOL_VERSION || announcement.profileId == local.id) {
            respond(false); return@synchronized
        }
        if (sessions.any { (id, session) -> id != endpoint && session.expectedProfileId == announcement.profileId } ||
            pendingApprovals.keys.any { it != endpoint && peer(it)?.profileId == announcement.profileId }) {
            respond(false); return@synchronized
        }
        if (peer(endpoint) == null) rememberPeer(NearbyPeer(endpoint, announcement.profileId, announcement.username))
        if (callbacks.isExistingConnection(announcement.profileId)) {
            sessions[endpoint] = Session(announcement.profileId)
            updatePeer(endpoint, PeerStatus.AUTHENTICATING)
            respond(true)
        } else {
            pendingApprovals[endpoint] = respond
            publishPeers()
            mutableState.value = mutableState.value.copy(incomingRequest = IncomingNearbyRequest(endpoint, announcement.profileId, announcement.username))
        }
    }
    override fun shouldAcceptVerification(endpoint: String): Boolean = synchronized(lock) { endpoint in sessions }
    override fun didReceive(endpoint: String, data: ByteArray): Unit = synchronized(lock) {
        if (endpoint !in sessions || profile == null) return@synchronized
        try {
            val packet = SyncCodec.decodePacket(data)
            require(packet.count in 1..10_000 && packet.index in 0 until packet.count && packet.data.size <= CHUNK_SIZE)
            val incoming = transfers.getOrPut(endpoint) { mutableMapOf() }
            require(packet.transferId in incoming || incoming.size < 8) { "Too many incomplete nearby transfers." }
            val transfer = incoming.getOrPut(packet.transferId) { IncomingTransfer(packet.count) }
            require(transfer.count == packet.count) { "A nearby transfer was inconsistent." }
            transfer.chunks[packet.index] = packet.data
            if (transfer.chunks.size == transfer.count) {
                incoming.remove(packet.transferId)
                val complete = ByteArrayOutputStream().apply { for (index in 0 until transfer.count) write(transfer.chunks.getValue(index)) }.toByteArray()
                receive(endpoint, SyncCodec.decodeMessage(complete))
            }
        } catch (failure: Exception) { fail(endpoint, failure.message ?: "A nearby device sent an invalid message.") }
    }
    override fun didChange(endpoint: String, state: PeerConnectionState): Unit = synchronized(lock) {
        if (profile == null) return@synchronized
        when (state) {
            PeerConnectionState.CONNECTING -> updatePeer(endpoint, PeerStatus.AUTHENTICATING)
            PeerConnectionState.CONNECTED -> authenticate(endpoint)
            PeerConnectionState.REJECTED -> { clearApproval(endpoint); fail(endpoint, "The connection request was declined.") }
            PeerConnectionState.DISCONNECTED -> {
                val departedProfileId = peer(endpoint)?.profileId
                clearApproval(endpoint); sessions.remove(endpoint); transfers.remove(endpoint)
                fallbackTimers.remove(endpoint)?.invalidate()
                if (endpoint !in discovered) removePeer(endpoint)
                else updatePeer(endpoint, PeerStatus.AVAILABLE)
                val found = mutableState.value.peers.firstOrNull { it.profileId == departedProfileId }
                if (found != null && callbacks.isExistingConnection(found.profileId) && checkNotNull(profile).id < found.profileId) connect(found)
            }
        }
    }
}
