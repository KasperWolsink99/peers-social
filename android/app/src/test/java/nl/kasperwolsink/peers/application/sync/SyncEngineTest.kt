package nl.kasperwolsink.peers.application.sync

import java.util.UUID
import org.junit.Assert.*
import org.junit.Test
import nl.kasperwolsink.peers.application.api.*
import nl.kasperwolsink.peers.application.domain.*

class SyncEngineTest {
    @Test fun approvedPeersAuthenticateExchangeChunkedContentAndPersistSyncMetadata() {
        PairFixture().use { fixture ->
            val largeImage = ByteArray(50_000) { (it % 251).toByte() }
            val alicePost = fixture.alice.createPost("Alice", largeImage)
            val comment = fixture.alice.addComment(alicePost.id, "Comment")
            fixture.alice.toggleLike(alicePost.id)
            val bobPost = fixture.bob.createPost("Bob", image)
            fixture.connect()
            assertEquals(setOf(alicePost.id, bobPost.id), fixture.alice.contentState.value.posts.map { it.id }.toSet())
            assertEquals(setOf(alicePost.id, bobPost.id), fixture.bob.contentState.value.posts.map { it.id }.toSet())
            assertArrayEquals(largeImage, fixture.bob.contentState.value.postImages[alicePost.imageId])
            assertEquals(listOf(comment.id), fixture.bob.contentState.value.commentsByPost[alicePost.id]?.map { it.id })
            assertEquals(1, fixture.bob.contentState.value.likeCounts[alicePost.id])
            assertEquals(1, fixture.alice.currentProfile?.connectionCount)
            assertEquals(2L, fixture.alice.currentProfile?.revision)
            assertTrue(verifyProfile(checkNotNull(fixture.alice.currentProfile)))
            assertEquals(testTime, fixture.alice.lastSyncDate(checkNotNull(fixture.bob.currentProfile).id))
            assertEquals(testTime, fixture.aliceStore.syncDates[checkNotNull(fixture.bob.currentProfile).id])
            fixture.alice.deletePost(alicePost.id)
            fixture.alice.requestSync(); fixture.network.drain()
            assertFalse(fixture.bob.imageExists(alicePost.imageId))
            assertTrue(fixture.bob.storageSnapshot().validDeletionSignatures)
            assertEquals(listOf(bobPost.id), fixture.bob.contentState.value.posts.map { it.id })
        }
    }

    @Test fun declineAndDepartureClearApprovalWithoutExchangingContent() {
        for (depart in listOf(false, true)) PairFixture().use { fixture ->
            val post = fixture.alice.createPost("Private", image)
            fixture.discoverAndRequest()
            assertNotNull(fixture.bob.peerState.value.incomingRequest)
            if (depart) fixture.network.depart() else fixture.bob.respondToNearbyRequest(false)
            fixture.network.drain()
            assertNull(fixture.bob.peerState.value.incomingRequest)
            assertFalse(post.id in fixture.bob.contentState.value.posts.map { it.id })
            assertTrue(fixture.bob.graphState.value.connectedProfileIds.isEmpty())
        }
    }

    @Test fun malformedAuthenticationProofDoesNotPersistAConnection() {
        PairFixture().use { fixture ->
            fixture.network.corruptProof = true
            fixture.connect(expectSuccess = false)
            assertTrue(fixture.aliceStore.connections.isEmpty())
            assertTrue(fixture.bobStore.connections.isEmpty())
            assertTrue(fixture.alice.peerState.value.error != null || fixture.bob.peerState.value.error != null)
        }
    }

    @Test fun inconsistentPacketCountsFailTheSession() {
        PairFixture().use { fixture ->
            fixture.connect()
            val delegate = checkNotNull(fixture.network.transports.getValue("alice").delegate)
            val id = UUID.randomUUID()
            delegate.didReceive("bob", SyncCodec.encodePacket(TransportPacket(id, 0, 2, byteArrayOf(1))))
            delegate.didReceive("bob", SyncCodec.encodePacket(TransportPacket(id, 1, 3, byteArrayOf(2))))
            assertNotNull(fixture.alice.peerState.value.error)
        }
    }

    @Test fun reconnectAutomaticallyCatchesUpAnExistingBilateralConnection() {
        PairFixture().use { fixture ->
            fixture.connect()
            fixture.network.depart(); fixture.network.drain()
            val post = fixture.alice.createPost("While apart", image)
            fixture.network.discover(); fixture.network.drain()
            assertNull(fixture.bob.peerState.value.incomingRequest)
            assertEquals(listOf(post.id), fixture.bob.contentState.value.posts.map { it.id })
            assertTrue(fixture.bob.peerState.value.peers.all { it.status == PeerStatus.CONNECTED })
        }
    }

    private class PairFixture : AutoCloseable {
        val network = Network()
        val aliceStore = MemoryRepositories()
        val bobStore = MemoryRepositories()
        private fun app(seed: Int, endpoint: String, store: MemoryRepositories): PeersApplication {
            val keys = object : PrivateKeyStore {
                override fun load() = ByteArray(32) { seed.toByte() }
                override fun save(seed: ByteArray) = Unit
            }
            return PeersApplication(IdentityService(keys), { store.repositories }, ApplicationClock { testTime },
                network.transport(endpoint), QuietScheduler())
        }
        val alice = app(1, "alice", aliceStore)
        val bob = app(2, "bob", bobStore)
        init { alice.createProfile("alice", "Alice"); bob.createProfile("bob", "Bob") }
        fun discoverAndRequest() {
            network.discover(); network.drain()
            alice.requestNearbyConnection("bob"); network.drain()
        }
        fun connect(expectSuccess: Boolean = true) {
            discoverAndRequest()
            bob.respondToNearbyRequest(true); network.drain()
            if (expectSuccess) {
                assertEquals(PeerStatus.CONNECTED, alice.peerState.value.peers.single().status)
                assertEquals(PeerStatus.CONNECTED, bob.peerState.value.peers.single().status)
            }
        }
        override fun close() { alice.close(); bob.close() }
    }

    private class QuietScheduler : SyncScheduler {
        override fun schedule(delaySeconds: Double, action: () -> Unit) = ScheduledTask { }
    }

    /** Queued packet transport for protocol unit tests, not the Android socket adapter. */
    private class Network {
        val transports = linkedMapOf<String, TestTransport>()
        private val events = ArrayDeque<() -> Unit>()
        private var nearby = false
        private var linked = false
        var corruptProof = false
        fun transport(id: String) = TestTransport(id).also { transports[id] = it }
        fun drain() {
            var count = 0
            while (events.isNotEmpty()) { check(count++ < 1000) { "Protocol did not settle." }; events.removeFirst().invoke() }
        }
        fun discover() {
            nearby = true
            for ((id, transport) in transports) for ((otherId, other) in transports) if (id != otherId) {
                events.add { transport.delegate?.didFind(otherId, checkNotNull(other.context)) }
            }
        }
        fun depart() {
            nearby = false
            for ((id, transport) in transports) for (otherId in transports.keys) if (id != otherId) {
                events.add { transport.delegate?.didLose(otherId) }
            }
            disconnect()
        }
        private fun disconnect() {
            linked = false
            for ((id, transport) in transports) for (otherId in transports.keys) if (id != otherId) {
                events.add { transport.delegate?.didChange(otherId, PeerConnectionState.DISCONNECTED) }
            }
        }
        inner class TestTransport(private val id: String) : PeerTransport {
            override var delegate: PeerTransportDelegate? = null
            var context: ByteArray? = null
            override fun start(context: ByteArray) { this.context = context.copyOf() }
            override fun stop() { context = null }
            override fun disconnect(endpoint: String) { if (linked) this@Network.disconnect() }
            override fun requestConnection(endpoint: String, context: ByteArray, completion: (Exception?) -> Unit) {
                if (!nearby) { completion(IllegalStateException("Not nearby.")); return }
                events.add {
                    transports.getValue(endpoint).delegate?.didRequestConnection(id, context) { accepted ->
                        if (accepted && delegate?.shouldAcceptVerification(endpoint) == true &&
                            transports.getValue(endpoint).delegate?.shouldAcceptVerification(id) == true) {
                            linked = true
                            events.add { delegate?.didChange(endpoint, PeerConnectionState.CONNECTED) }
                            events.add { transports.getValue(endpoint).delegate?.didChange(id, PeerConnectionState.CONNECTED) }
                        } else {
                            events.add { delegate?.didChange(endpoint, PeerConnectionState.REJECTED) }
                            events.add { transports.getValue(endpoint).delegate?.didChange(id, PeerConnectionState.REJECTED) }
                        }
                    }
                }
                completion(null)
            }
            override fun send(endpoint: String, data: ByteArray, completion: (Exception?) -> Unit) {
                if (!linked) { completion(IllegalStateException("Disconnected.")); return }
                var forwarded = data.copyOf()
                if (corruptProof) {
                    val packet = SyncCodec.decodePacket(data)
                    if (packet.count == 1 && SyncCodec.decodeMessage(packet.data) is WireMessage.Proof) {
                        forwarded = SyncCodec.encodePacket(packet.copy(data = SyncCodec.encodeMessage(WireMessage.Proof(ByteArray(64)))))
                    }
                }
                events.add { if (linked) transports.getValue(endpoint).delegate?.didReceive(id, forwarded) }
                completion(null)
            }
        }
    }
}
