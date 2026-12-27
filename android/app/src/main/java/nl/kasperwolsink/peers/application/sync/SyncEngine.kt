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
    fun data(): SyncDataService
    fun applyRecords(records: List<SyncRecord>, photoData: ByteArray?, incoming: IncomingBatch): Boolean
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
    companion object {
        const val PROTOCOL_VERSION = 1
        private const val CHUNK_SIZE = 20_000
        private const val MAX_CHUNKS = 16
        private const val PAGE_SIZE = 32
        private const val PAGE_BYTES = 240_000
        private const val WINDOW = 96 * 1024
    }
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
    private val fallbackTimers = mutableMapOf<String, ScheduledTask>()
    private val expiry = mutableMapOf<String, ScheduledTask>()
    private val retries = mutableMapOf<String, ScheduledTask>()
    private val attempts = mutableMapOf<String, Int>()
    private val blocked = mutableSetOf<String>()

    private fun log(message: String) {
        val state = mutableState.value
        mutableState.value = state.copy(events = (state.events + "${java.time.Instant.now()} $message").takeLast(100))
    }
    private fun watchRequest(endpoint: String, session: Session) {
        session.deadline = schedule(20.0) {
            if (sessions[endpoint] === session) fail(endpoint, "Connection timed out.", retry = true)
        }
    }
    private fun autoConnect(id: String, retry: Boolean = false) {
        val local = profile ?: return
        fun candidate() = mutableState.value.peers.firstOrNull {
            it.profileId == id && it.endpointId in discovered && id !in blocked &&
                callbacks.isExistingConnection(id) && sessions.values.none { s -> s.expectedProfileId == id }
        }
        if (id in retries) return
        val target = candidate() ?: return
        val count = attempts[id] ?: 0
        if (!retry && count == 0 && local.id < id) { connect(target); return }
        // Stagger retries after a shared disconnect so only one peer usually dials.
        val backoff = listOf(2, 5, 10, 30, 60)[count]
        val delay = if (retry || count > 0) backoff + (if (local.id > id) 2 else 0) else (8..12).random()
        if (retry) attempts[id] = minOf(count + 1, 4)
        log("Connect in ${delay}s @${target.username}")
        retries[id] = schedule(delay.toDouble()) {
            retries.remove(id)
            candidate()?.let(::connect)
        }
    }
    private var watchdog: ScheduledTask? = null
    private var nextScan = Long.MAX_VALUE
    private var nextReset = 0L
    private var visible = false
    private val starting = mutableMapOf<RadioService, Long>()
    private val failures = mutableMapOf<RadioService, Int>()
    private val retryAt = mutableMapOf<RadioService, Long>()
    private val elapsed = kotlin.time.TimeSource.Monotonic.markNow()
    private fun now() = elapsed.elapsedNow().inWholeMilliseconds
    private fun planScan() {
        nextScan = now() + (if (visible) 30_000 else 120_000) + (-3000..3000).random()
    }
    fun setNearbyVisible(value: Boolean) = synchronized(lock) {
        visible = value
        if (nextScan > now()) planScan()
        if (watchdog != null) armWatchdog()
    }
    fun refreshNearby() = synchronized(lock) {
        mutableState.value.peers.filter { peer ->
            peer.endpointId in discovered && callbacks.isExistingConnection(peer.profileId) &&
                peer.profileId !in blocked && sessions.values.none { it.expectedProfileId == peer.profileId }
        }.forEach(::connect)
        radioChanged("Manual refresh")
    }
    override fun radioChanged(reason: String): Unit = synchronized(lock) {
        if (watchdog == null) return@synchronized
        log(reason)
        nextScan = 0
        retryAt.keys.toList().forEach { retryAt[it] = 0L }
        checkRadio()
    }
    private fun status(service: RadioService, value: String) {
        mutableState.value = mutableState.value.copy(radio = mutableState.value.radio + (service to value))
        log("$service $value")
    }
    override fun radioResult(service: RadioService, error: String?): Unit = synchronized(lock) {
        if (starting.remove(service) == null) return@synchronized
        if (error != null) {
            val count = failures[service] ?: 0
            failures[service] = count + 1
            val delay = listOf(2, 5, 10, 30, 60)[minOf(count, 4)]
            retryAt[service] = now() + delay * 1000
            status(service, "Retrying · $error")
        } else {
            failures[service] = 0
            retryAt.remove(service)
            status(service, "Active")
            if (service == RadioService.DISCOVERY) mutableState.value = mutableState.value.copy(transportError = null)
        }
        armWatchdog()
    }
    private fun armWatchdog() {
        watchdog?.invalidate()
        val delay = (retryAt.values + nextScan).map { it - now() }.filter { it > 0 }.minOrNull() ?: 10_000L
        watchdog = schedule(minOf(delay, 10_000L) / 1000.0, ::checkRadio)
    }
    private fun markStarting(service: RadioService) {
        starting[service] = now()
        retryAt.remove(service)
        status(service, "Starting")
        if (service == RadioService.DISCOVERY) {
            planScan()
            // The new scan must establish reachability again. Keep live sessions intact.
            discovered.toList().forEach(::expireDiscovery)
        }
    }
    private fun checkRadio() {
        val radio = transport as? RefreshableTransport ?: return
        starting.filterValues { now() - it >= 20_000 }.keys.forEach { radioResult(it, "Start timed out") }
        armWatchdog()
        if (starting.isNotEmpty() || pendingApprovals.isNotEmpty() ||
            sessions.values.any { !it.authenticated || it.busy() }) return
        val due = RadioService.entries.filter { service ->
            retryAt[service]?.let { it <= now() } ?: (service == RadioService.DISCOVERY && nextScan <= now())
        }
        val count = due.maxOfOrNull { failures[it] ?: 0 } ?: return
        if (count >= 5 && sessions.isEmpty() && nextReset <= now()) {
            nextReset = now() + 300_000
            log("Reset idle transport")
            RadioService.entries.forEach(::markStarting)
            radio.start(announcement())
        } else {
            val services = if (count == 3 && sessions.isEmpty()) RadioService.entries else due
            services.forEach { markStarting(it); radio.restart(it) }
        }
    }

    private var debounceTimer: ScheduledTask? = null
    private var maximumWaitTimer: ScheduledTask? = null
    private val changedEndpoints = mutableSetOf<String>()

    init { transport.bindCallbackMonitor(lock); transport.delegate = this }

    private enum class Awaiting { OFFER, REQUEST, RECORDS, FETCH_OR_ACK, IMAGE }

    // Responder graph, initiator graph, responder content, initiator content.
    private class Exchange(val id: UUID, val incomingBatch: IncomingBatch) {
        var missingMedia = false
        var phase = 0
        var page = 0
        var awaiting = Awaiting.OFFER
        var inventory: SyncInventory? = null
        var commentLikes = false
        var source = emptyList<SyncRecord>()
        var cursor = 0
        var last = false
        var expected = emptyList<RecordInfo>()
        var records = emptyList<SyncRecord>()
        var record = 0
        var image = 0
        var outgoing: ByteArray? = null
        var offset = 0
        var incoming = ByteArrayOutputStream()
    }

    private class Session(var expectedProfileId: String?) {
        var localChallenge: ByteArray? = null
        var remoteProfile: Profile? = null
        var localConnection: ProfileConnection? = null
        var remoteConnection: ProfileConnection? = null
        var authenticated = false
        var exchange: Exchange? = null
        var deadline: ScheduledTask? = null
        var transfer: IncomingTransfer? = null
        var followUpReason: SyncReason? = null
        fun busy() = exchange != null
    }
    private class IncomingTransfer(val id: UUID, val count: Int) {
        var next = 0
        val bytes = ByteArrayOutputStream()
    }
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
        expiry.remove(peer.profileId)?.invalidate()
        mutableState.value = mutableState.value.copy(recent = mutableState.value.recent - peer.profileId)
        endpointPeers.remove(peer.endpointId)
        endpointPeers[peer.endpointId] = peer
        publishPeers()
    }
    private fun removePeer(endpoint: String) {
        val lost = endpointPeers.remove(endpoint) ?: return
        val id = lost.profileId
        if (endpointPeers.values.none { it.profileId == id }) {
            mutableState.value = mutableState.value.copy(recent = mutableState.value.recent + (id to lost))
            expiry[id] = schedule(20.0) {
                mutableState.value = mutableState.value.copy(recent = mutableState.value.recent - id)
                expiry.remove(id)
                attempts.remove(id)
            }
        }
        publishPeers()
    }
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
        if (transport is RefreshableTransport) {
            RadioService.entries.forEach(::markStarting)
            armWatchdog()
        }
        try { transport.start(announcement()) } catch (failure: Exception) { didFail(failure) }
    }
    fun updateCurrentProfile(profile: Profile): Unit = synchronized(lock) { this.profile = profile }
    fun stop(): Unit = synchronized(lock) { stopInternal() }
    private fun stopInternal() {
        generation++
        watchdog?.invalidate()
        watchdog = null
        starting.clear()
        retryAt.clear()
        failures.clear()
        expiry.values.forEach { it.invalidate() }
        retries.values.forEach { it.invalidate() }
        expiry.clear()
        retries.clear()
        attempts.clear()
        blocked.clear()
        profile = null
        identity = null
        val handlers = pendingApprovals.values.toList()
        pendingApprovals.clear()
        sessions.values.forEach { it.deadline?.invalidate() }
        sessions.clear()
        discovered.clear()
        endpointPeers.clear()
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
            blocked.remove(requested.profileId)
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
        if (peer.endpointId !in discovered) return
        retries.remove(peer.profileId)?.invalidate()
        fallbackTimers.remove(peer.endpointId)?.invalidate()
        updatePeer(peer.endpointId, PeerStatus.REQUESTING)
        val session = Session(peer.profileId)
        sessions[peer.endpointId] = session
        log("Request @${peer.username}")
        watchRequest(peer.endpointId, session)
        publishPeers()
        try {
            transport.requestConnection(peer.endpointId, announcement()) { failure -> synchronized(lock) {
                if (failure != null && sessions[peer.endpointId] === session && session.localChallenge == null) fail(peer.endpointId, failure.message ?: "Connection failed.", retry = true)
            } }
        } catch (failure: Exception) { fail(peer.endpointId, failure.message ?: "Connection failed.", retry = true) }
    }
    fun respondToIncomingRequest(accept: Boolean): Unit = synchronized(lock) {
        val request = mutableState.value.incomingRequest ?: return@synchronized
        val handler = pendingApprovals.remove(request.endpointId) ?: return@synchronized
        mutableState.value = mutableState.value.copy(incomingRequest = null)
        if (accept) {
            sessions[request.endpointId] = Session(request.profileId).also { watchRequest(request.endpointId, it) }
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
            require(count <= MAX_CHUNKS) { "Sync message is too large." }
            if (!session.authenticated || session.busy()) progress(endpoint, session)
            val id = UUID.randomUUID()
            for (index in 0 until count) {
                if (sessions[endpoint] !== session) break
                val chunk = data.copyOfRange(index * CHUNK_SIZE, minOf((index + 1) * CHUNK_SIZE, data.size))
                transport.send(endpoint, SyncCodec.encodePacket(TransportPacket(id, index, count, chunk))) { failure -> synchronized(lock) {
                    if (failure != null && sessions[endpoint] === session) fail(endpoint, failure.message ?: "Could not send sync data.", retry = true)
                } }
            }
        } catch (failure: Exception) { fail(endpoint, failure.message ?: "Could not send sync data.", retry = true) }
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
        if (session.authenticated && (message is WireMessage.Identity || message is WireMessage.Proof ||
                message is WireMessage.Connection)) return
        val mayChangeData = message is WireMessage.Proof || message is WireMessage.Connection ||
            message is WireMessage.Records || (message is WireMessage.Image && message.last)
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
                is WireMessage.Start -> {
                    if (!session.authenticated) return
                    val active = session.exchange
                    val remote = checkNotNull(session.remoteProfile)
                    if (active != null && (active.phase != 0 || active.page != 0 ||
                            active.awaiting != Awaiting.OFFER || local.id <= remote.id)) return
                    val exchange = Exchange(message.id, IncomingBatch(remote.id, clock.now()))
                    session.exchange = exchange
                    updatePeer(endpoint, PeerStatus.SYNCING)
                    offer(endpoint, exchange, remote.id)
                }
                else -> session.exchange?.let { handleExchange(endpoint, session, it, message) }
            }
        } finally {
            if (before != null) {
                val after = callbacks.inventory(InventoryScope.Local)
                if (after != null && before != after) scheduleChanges(sessions.keys.filter { it != endpoint }.toSet())
            }
        }
    }
    private fun progress(endpoint: String, session: Session) {
        session.deadline?.invalidate()
        session.deadline = schedule(timing.inactivity) {
            if (sessions[endpoint] === session) {
                if (session.busy()) didCompleteSync?.invoke(endpoint, false)
                fail(endpoint, "Nearby transfer timed out.", retry = true)
            }
        }
    }

    private fun offer(endpoint: String, x: Exchange, recipient: String) {
        if (x.cursor == 0) x.source = callbacks.data().records(recipient, x.phase < 2, x.commentLikes)
        val page = mutableListOf<SyncRecord>()
        var size = 0
        while (x.cursor < x.source.size && page.size < PAGE_SIZE) {
            val item = x.source[x.cursor]
            val bytes = SyncCodec.encodeMessage(WireMessage.Records(x.id, x.page, listOf(item))).size
            if (bytes > PAGE_BYTES) {
                x.cursor++
                continue
            }
            if (size + bytes > PAGE_BYTES) break
            page.add(item)
            size += bytes
            x.cursor++
        }
        x.records = page
        x.last = x.cursor == x.source.size
        x.awaiting = Awaiting.REQUEST
        send(endpoint, WireMessage.Offer(x.id, x.phase, x.page, x.last, x.records.map { it.info }, commentLikes = true))
    }

    private fun handleExchange(endpoint: String, session: Session, x: Exchange, message: WireMessage) {
        when (message) {
            is WireMessage.Offer -> {
                if (x.phase < 2) x.commentLikes = message.commentLikes
                require(x.awaiting == Awaiting.OFFER && message.id == x.id && message.page == x.page && message.phase == x.phase)
                require(message.items.size <= PAGE_SIZE && (message.last || message.items.isNotEmpty()))
                require(message.items.all { (it.kind == "profile" || it.kind == "connection") == (x.phase < 2) })
                val scope = if (x.phase < 2) InventoryScope.Graph else InventoryScope.Content
                val local = x.inventory ?: checkNotNull(callbacks.inventory(scope)).also { x.inventory = it }
                val indices = message.items.indices.filter { message.items[it].missingFrom(local) }
                x.last = message.last
                x.expected = indices.map { message.items[it] }
                x.awaiting = Awaiting.RECORDS
                send(endpoint, WireMessage.Request(x.id, x.page, indices))
            }
            is WireMessage.Request -> {
                require(x.awaiting == Awaiting.REQUEST && message.id == x.id && message.page == x.page)
                require(message.indices.size <= x.records.size && message.indices.zipWithNext().all { it.first < it.second })
                x.records = message.indices.map { x.records[it] }
                x.awaiting = Awaiting.FETCH_OR_ACK
                send(endpoint, WireMessage.Records(x.id, x.page, x.records))
            }
            is WireMessage.Records -> {
                require(x.awaiting == Awaiting.RECORDS && message.id == x.id && message.page == x.page)
                require(message.records.map { it.info } == x.expected)
                x.records = message.records
                consume(endpoint, session, x)
            }
            is WireMessage.Fetch -> {
                require(x.awaiting == Awaiting.FETCH_OR_ACK && message.id == x.id && message.page == x.page)
                val record = x.records[message.record]
                require(message.image in record.info.hashes.indices && message.offset == x.offset)
                if (x.outgoing == null) {
                    require(message.record > x.record || (message.record == x.record && message.image >= x.image))
                    x.record = message.record
                    x.image = message.image
                    x.outgoing = callbacks.data().media(record, x.image) ?: byteArrayOf()
                }
                require(message.record == x.record && message.image == x.image)
                val data = checkNotNull(x.outgoing)
                require(data.size <= ImagePolicy.MAXIMUM_BYTES)
                if (data.isEmpty()) x.missingMedia = true
                val end = minOf(x.offset + WINDOW, data.size)
                val response = WireMessage.Image(x.id, x.page, x.record, x.image, x.offset,
                    data.copyOfRange(x.offset, end), end == data.size)
                if (response.last) {
                    x.outgoing = null
                    x.image++
                    x.offset = 0
                } else x.offset = end
                send(endpoint, response)
            }
            is WireMessage.Image -> {
                require(x.awaiting == Awaiting.IMAGE && message.id == x.id && message.page == x.page)
                require(message.record == x.record && message.image == x.image && message.offset == x.incoming.size())
                require(message.data.size <= WINDOW && (message.last || message.data.size == WINDOW))
                require(message.offset + message.data.size <= ImagePolicy.MAXIMUM_BYTES)
                x.incoming.write(message.data)
                if (!message.last) {
                    fetch(endpoint, x)
                    return
                }
                val bytes = x.incoming.toByteArray()
                x.incoming = ByteArrayOutputStream()
                val record = x.records[x.record]
                if (bytes.isEmpty()) {
                    x.missingMedia = true
                    // The source lost this file. Allow the reverse phase to repair it.
                    x.record++
                    x.image = 0
                } else if (record is SyncRecord.Publication) {
                    callbacks.data().stage(record.value, x.image, bytes, x.incomingBatch)
                    x.image++
                } else {
                    require(record is SyncRecord.Photo && PostImage(record.value.imageHash).matches(bytes))
                    check(callbacks.applyRecords(listOf(record), bytes, x.incomingBatch))
                    x.record++
                    x.image = 0
                }
                consume(endpoint, session, x)
            }
            is WireMessage.Ack -> {
                require(x.awaiting == Awaiting.FETCH_OR_ACK && message.id == x.id && message.page == x.page && x.outgoing == null)
                advance(endpoint, session, x, sentPage = true)
            }
            else -> error("Unexpected sync message.")
        }
    }

    private fun fetch(endpoint: String, x: Exchange) {
        x.awaiting = Awaiting.IMAGE
        send(endpoint, WireMessage.Fetch(x.id, x.page, x.record, x.image, x.incoming.size()))
    }

    private fun consume(endpoint: String, session: Session, x: Exchange) {
        while (x.record < x.records.size) {
            val record = x.records[x.record]
            // The graph phase may have rejected an author's profile. Keep wire indices intact.
            val authors = checkNotNull(x.inventory).profiles
            if (record is SyncRecord.Photo && record.value.profileId !in authors) {
                x.record++
                continue
            }
            if (record is SyncRecord.Publication) {
                if (record.value.posterId !in authors || !TextLimit.DESCRIPTION.acceptsSigned(record.value.description)) {
                    x.record++
                    continue
                }
                val images = record.value.images
                // Verify the signed hash list before consulting the local image store.
                if (x.image == 0) callbacks.data().validatePost(record.value, checkNotNull(profile).id)
                while (x.image < images.size && callbacks.data().hasImage(images[x.image])) x.image++
            }
            if (x.image < record.info.hashes.size) {
                fetch(endpoint, x)
                return
            }
            val start = x.record++
            while (x.record < x.records.size && x.records[x.record].info.hashes.isEmpty()) x.record++
            check(callbacks.applyRecords(x.records.subList(start, x.record), null, x.incomingBatch))
            x.image = 0
        }
        send(endpoint, WireMessage.Ack(x.id, x.page))
        if (sessions[endpoint] === session) advance(endpoint, session, x, sentPage = false)
    }

    private fun advance(endpoint: String, session: Session, x: Exchange, sentPage: Boolean) {
        x.page++
        x.record = 0
        x.image = 0
        x.records = emptyList()
        x.expected = emptyList()
        if (x.last) {
            x.phase++
            x.cursor = 0
            x.source = emptyList()
            x.inventory = null
        }
        val remote = checkNotNull(session.remoteProfile)
        if (x.phase == 4) {
            session.exchange = null
            session.deadline?.invalidate()
            if (x.missingMedia) {
                updatePeer(endpoint, PeerStatus.FAILED, "Some nearby images were unavailable.")
            } else {
                callbacks.data().finishBatch(remote.id)
                recordSync(remote.id)
                updatePeer(endpoint, PeerStatus.CONNECTED)
            }
            finishSync(endpoint, !x.missingMedia)
        } else if (sentPage != x.last) {
            // The sender keeps its turn between pages and hands it over at the phase boundary.
            offer(endpoint, x, remote.id)
        } else {
            x.awaiting = Awaiting.OFFER
            progress(endpoint, session)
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
        session.deadline?.invalidate()
        session.authenticated = true
        attempts.remove(remote.id)
        blocked.remove(remote.id)
        mutableState.value = mutableState.value.copy(error = null)
        log("Authenticated @${remote.username}")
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
        val id = UUID.randomUUID()
        session.exchange = Exchange(id, IncomingBatch(checkNotNull(session.remoteProfile).id, clock.now()))
        updatePeer(endpoint, PeerStatus.SYNCING)
        log("Sync ${reason.value} $endpoint")
        didStartSync?.invoke(endpoint, reason)
        send(endpoint, WireMessage.Start(id))
    }
    private fun finishSync(endpoint: String, succeeded: Boolean) {
        log("Sync ${if (succeeded) "completed" else "failed"} $endpoint")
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
    private fun fail(endpoint: String, message: String, retry: Boolean = false) {
        val id = peer(endpoint)?.profileId
        log("Failed $endpoint $message")
        if (!retry && id != null && callbacks.isExistingConnection(id)) {
            blocked.add(id)
            retries.remove(id)?.invalidate()
        }
        sessions.remove(endpoint)?.deadline?.invalidate()
        fallbackTimers.remove(endpoint)?.invalidate()
        if (endpoint !in discovered) removePeer(endpoint) else updatePeer(endpoint, PeerStatus.FAILED, message)
        setError(message)
        transport.disconnect(endpoint)
        if (retry && id != null) autoConnect(id, retry = true)
    }

    override fun didFail(error: Exception): Unit = synchronized(lock) {
        if (profile != null) {
            val message = error.message ?: "Peer transport failed."
            log("Transport error: $message")
            mutableState.value = mutableState.value.copy(transportError = message, error = message)
        }
    }
    override fun didFind(endpoint: String, context: ByteArray): Unit = synchronized(lock) {
        val local = profile ?: return@synchronized
        val announcement = runCatching { SyncCodec.decodeAnnouncement(context) }.getOrNull() ?: return@synchronized
        if (!TextLimit.USERNAME.acceptsSigned(announcement.username) ||
            announcement.protocolVersion != PROTOCOL_VERSION || announcement.profileId == local.id) return@synchronized
        mutableState.value = mutableState.value.copy(transportError = null)
        log("Found @${announcement.username} $endpoint")
        discovered.add(endpoint)
        val found = peer(endpoint)?.takeIf { it.profileId == announcement.profileId }?.copy(username = announcement.username)
            ?: NearbyPeer(endpoint, announcement.profileId, announcement.username)
        rememberPeer(found)
        autoConnect(found.profileId)
    }
    override fun didLose(endpoint: String): Unit = synchronized(lock) {
        log("Lost $endpoint")
        expireDiscovery(endpoint)
    }
    private fun expireDiscovery(endpoint: String) {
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
            !TextLimit.USERNAME.acceptsSigned(announcement.username) ||
            announcement.protocolVersion != PROTOCOL_VERSION || announcement.profileId == local.id) {
            respond(false); return@synchronized
        }
        if (sessions.any { (id, session) -> id != endpoint && session.expectedProfileId == announcement.profileId } ||
            pendingApprovals.keys.any { it != endpoint && peer(it)?.profileId == announcement.profileId }) {
            respond(false); return@synchronized
        }
        log("Incoming @${announcement.username} $endpoint")
        val known = peer(endpoint)
        if (known != null && known.profileId != announcement.profileId) {
            respond(false); return@synchronized
        }
        if (known == null) rememberPeer(NearbyPeer(endpoint, announcement.profileId, announcement.username))
        if (callbacks.isExistingConnection(announcement.profileId)) {
            sessions[endpoint]?.let {
                if (it.localChallenge != null || local.id < announcement.profileId) {
                    respond(false); return@synchronized
                }
                it.deadline?.invalidate()
            }
            retries.remove(announcement.profileId)?.invalidate()
            sessions[endpoint] = Session(announcement.profileId).also { watchRequest(endpoint, it) }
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
            val session = checkNotNull(sessions[endpoint])
            require(data.size <= 32_768)
            val packet = SyncCodec.decodePacket(data)
            require(packet.count in 1..MAX_CHUNKS && packet.data.size in 1..CHUNK_SIZE)
            val transfer = session.transfer ?: IncomingTransfer(packet.transferId, packet.count)
            require(transfer.id == packet.transferId && transfer.count == packet.count && packet.index == transfer.next)
            transfer.bytes.write(packet.data)
            transfer.next++
            if (transfer.next < transfer.count) {
                session.transfer = transfer
                progress(endpoint, session)
            } else {
                session.transfer = null
                receive(endpoint, SyncCodec.decodeMessage(transfer.bytes.toByteArray()))
                if (session.authenticated && !session.busy()) session.deadline?.invalidate()
            }
        } catch (failure: Exception) { fail(endpoint, failure.message ?: "A nearby device sent an invalid message.") }
    }
    override fun didChange(endpoint: String, state: PeerConnectionState): Unit = synchronized(lock) {
        if (profile == null) return@synchronized
        log("$state $endpoint")
        when (state) {
            PeerConnectionState.CONNECTING -> updatePeer(endpoint, PeerStatus.AUTHENTICATING)
            PeerConnectionState.CONNECTED -> authenticate(endpoint)
            PeerConnectionState.REJECTED -> { clearApproval(endpoint); fail(endpoint, "The connection request was declined.") }
            PeerConnectionState.DISCONNECTED -> {
                val departedProfileId = peer(endpoint)?.profileId
                clearApproval(endpoint); sessions.remove(endpoint)?.deadline?.invalidate()
                fallbackTimers.remove(endpoint)?.invalidate()
                if (endpoint !in discovered) removePeer(endpoint)
                else if (peer(endpoint)?.status != PeerStatus.FAILED) updatePeer(endpoint, PeerStatus.AVAILABLE)
                if (departedProfileId != null) autoConnect(departedProfileId, retry = true)
            }
        }
    }
}
