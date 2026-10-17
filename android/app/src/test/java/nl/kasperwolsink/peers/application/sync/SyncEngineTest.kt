package nl.kasperwolsink.peers.application.sync

import java.util.UUID
import org.junit.Assert.*
import org.junit.Test
import nl.kasperwolsink.peers.application.api.*
import nl.kasperwolsink.peers.application.domain.*

@org.junit.runner.RunWith(org.robolectric.RobolectricTestRunner::class)
@org.robolectric.annotation.Config(sdk = [28])
@org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
class SyncEngineTest {
    @Test fun endpointAliasesPublishOneProfileAndFallBackWhenLatestIsLost() {
        PairFixture().use { fixture ->
            val delegate = checkNotNull(fixture.network.transports.getValue("alice").delegate)
            val bob = checkNotNull(fixture.bob.currentProfile)
            val announcement = SyncCodec.encodeAnnouncement(Announcement(bob.username, bob.id, SyncEngine.PROTOCOL_VERSION))
            delegate.didFind("bob-old", announcement)
            delegate.didFind("bob-new", announcement)
            assertEquals(listOf("bob-new"), fixture.alice.peerState.value.peers.map { it.endpointId })
            delegate.didLose("bob-new")
            assertEquals(listOf("bob-old"), fixture.alice.peerState.value.peers.map { it.endpointId })
            delegate.didLose("bob-old")
            assertTrue(fixture.alice.peerState.value.peers.isEmpty())
        }
    }

    @Test fun rediscoveryAndEndpointAliasesPreserveTheActiveConnection() {
        PairFixture().use { fixture ->
            fixture.connect()
            val delegate = checkNotNull(fixture.network.transports.getValue("alice").delegate)
            val bob = checkNotNull(fixture.bob.currentProfile)
            val announcement = SyncCodec.encodeAnnouncement(Announcement(bob.username, bob.id, SyncEngine.PROTOCOL_VERSION))
            delegate.didFind("bob", announcement)
            delegate.didFind("bob-alias", announcement)
            val peer = fixture.alice.peerState.value.peers.single()
            assertEquals("bob", peer.endpointId)
            assertEquals(PeerStatus.CONNECTED, peer.status)
            delegate.didLose("bob") // Advertising loss alone must preserve the live session.
            assertEquals("bob", fixture.alice.peerState.value.peers.single().endpointId)
            fixture.alice.requestNearbyConnection("bob-alias")
            fixture.network.drain()
            assertEquals(PeerStatus.CONNECTED, fixture.alice.peerState.value.peers.single().status)
        }
    }

    @Test fun duplicateIncomingEndpointIsRejectedWithoutReplacingAnActiveSession() {
        PairFixture().use { fixture ->
            fixture.connect()
            val delegate = checkNotNull(fixture.network.transports.getValue("alice").delegate)
            val bob = checkNotNull(fixture.bob.currentProfile)
            val announcement = SyncCodec.encodeAnnouncement(Announcement(bob.username, bob.id, SyncEngine.PROTOCOL_VERSION))
            var accepted: Boolean? = null
            delegate.didRequestConnection("bob-alias", announcement) { accepted = it }
            assertEquals(false, accepted)
            assertEquals("bob", fixture.alice.peerState.value.peers.single().endpointId)
            assertEquals(PeerStatus.CONNECTED, fixture.alice.peerState.value.peers.single().status)
        }
    }

    @Test fun aliasDiscoveryDoesNotStartASecondPendingConnection() {
        PairFixture().use { fixture ->
            fixture.network.discover(); fixture.network.drain()
            fixture.alice.requestNearbyConnection("bob")
            val transport = fixture.network.transports.getValue("alice")
            val bob = checkNotNull(fixture.bob.currentProfile)
            val announcement = SyncCodec.encodeAnnouncement(Announcement(bob.username, bob.id, SyncEngine.PROTOCOL_VERSION))
            checkNotNull(transport.delegate).didFind("bob-alias", announcement)
            fixture.alice.requestNearbyConnection("bob-alias")
            assertEquals(1, transport.connectionRequests)
            assertEquals("bob", fixture.alice.peerState.value.peers.single().endpointId)
            assertEquals(PeerStatus.REQUESTING, fixture.alice.peerState.value.peers.single().status)
            fixture.network.drain()
            fixture.bob.respondToNearbyRequest(true); fixture.network.drain()
            assertEquals(PeerStatus.CONNECTED, fixture.alice.peerState.value.peers.single().status)
        }
    }

    @Test fun approvedPeersAuthenticateExchangeChunkedContentAndPersistSyncMetadata() {
        PairFixture().use { fixture ->
            val largeImage = image.copyOf(50_000)
            val alicePost = fixture.alice.createPost("Alice", listOf(largeImage))
            val comment = fixture.alice.addComment(alicePost.id, "Comment")
            fixture.alice.toggleLike(alicePost.id)
            val bobPost = fixture.bob.createPost("Bob", listOf(image))
            fixture.connect()
            assertEquals(setOf(alicePost.id, bobPost.id), fixture.alice.contentState.value.posts.map { it.id }.toSet())
            assertEquals(setOf(alicePost.id, bobPost.id), fixture.bob.contentState.value.posts.map { it.id }.toSet())
            assertArrayEquals(largeImage, fixture.bob.contentState.value.postImages[alicePost.images[0].id])
            assertEquals(listOf(comment.id), fixture.bob.contentState.value.commentsByPost[alicePost.id]?.map { it.id })
            assertEquals(1, fixture.bob.contentState.value.likeCounts[alicePost.id])
            assertEquals(1, fixture.alice.currentProfile?.connectionCount)
            assertEquals(2L, fixture.alice.currentProfile?.revision)
            assertTrue(verifyProfile(checkNotNull(fixture.alice.currentProfile)))
            assertEquals(testTime, fixture.alice.lastSyncDate(checkNotNull(fixture.bob.currentProfile).id))
            assertEquals(testTime, fixture.aliceStore.syncDates[checkNotNull(fixture.bob.currentProfile).id])
            fixture.alice.deletePost(alicePost.id)
            fixture.alice.requestSync(); fixture.network.drain()
            assertFalse(fixture.bob.imageExists(alicePost.images[0].id))
            assertTrue(fixture.bob.storageSnapshot().validDeletionSignatures)
            assertEquals(listOf(bobPost.id), fixture.bob.contentState.value.posts.map { it.id })
        }
    }

    @Test fun declineAndDepartureClearApprovalWithoutExchangingContent() {
        for (depart in listOf(false, true)) PairFixture().use { fixture ->
            val post = fixture.alice.createPost("Private", listOf(image))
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
            val post = fixture.alice.createPost("While apart", listOf(image))
            fixture.network.discover(); fixture.network.drain()
            assertNull(fixture.bob.peerState.value.incomingRequest)
            assertEquals(listOf(post.id), fixture.bob.contentState.value.posts.map { it.id })
            assertTrue(fixture.bob.peerState.value.peers.all { it.status == PeerStatus.CONNECTED })
        }
    }

    @Test fun debounceResetsAndMaximumWaitBoundsContinuousChanges() {
        PairFixture().use { f ->
            f.connect()
            val mark = f.alice.syncEventSnapshot().size
            f.alice.createPost("first", listOf(image))
            f.aliceScheduler.advance(4.0)
            f.alice.createPost("second", listOf(image))
            f.aliceScheduler.advance(4.0)
            assertEquals(mark, f.alice.syncEventSnapshot().size)
            f.aliceScheduler.advance(1.0); f.network.drain()
            assertEquals(2, f.bob.contentState.value.posts.size)
            val nextMark = f.alice.syncEventSnapshot().size
            repeat(8) {
                f.alice.createPost("continuous", listOf(image))
                f.aliceScheduler.advance(4.0)
            }
            f.network.drain()
            assertTrue(f.alice.syncEventSnapshot().drop(nextMark).any { it["reason"] == "localDataChanged" })
        }
    }

    @Test fun busyExchangeCoalescesLocalAndManualRequestsButIgnoresPeriodic() {
        for (reason in listOf(SyncReason.LOCAL_DATA_CHANGED, SyncReason.MANUAL, SyncReason.PERIODIC)) {
            PairFixture().use { f ->
                f.connect()
                val initiator = listOf(f.alice, f.bob).minBy { checkNotNull(it.currentProfile).id }
                val scheduler = if (initiator === f.alice) f.aliceScheduler else f.bobScheduler
                val mark = initiator.syncEventSnapshot().size
                initiator.requestSync() // Leave packets queued to keep the exchange busy.
                if (reason == SyncReason.LOCAL_DATA_CHANGED) {
                    initiator.createPost("during sync", listOf(image))
                    scheduler.advance(5.0)
                } else if (reason == SyncReason.MANUAL) {
                    initiator.requestSync(); initiator.requestSync()
                } else {
                    scheduler.advance(900.0)
                }
                f.network.drain()
                val starts = initiator.syncEventSnapshot().drop(mark).filter { it["kind"] == "started" }
                assertEquals(if (reason == SyncReason.PERIODIC) 1 else 2, starts.size)
                if (reason != SyncReason.PERIODIC) assertEquals(reason.value, starts.last()["reason"])
            }
        }
    }

    @Test fun invalidatedTimerCallbacksCannotStartAnExchange() {
        PairFixture().use { f ->
            f.connect()
            f.alice.createPost("first", listOf(image))
            f.alice.createPost("reset", listOf(image))
            val mark = f.alice.syncEventSnapshot().size
            f.aliceScheduler.fireCancelled()
            assertEquals(mark, f.alice.syncEventSnapshot().size)
            f.alice.requestSync(); f.network.drain()
            val completed = f.alice.syncEventSnapshot().size
            f.aliceScheduler.fireCancelled()
            assertEquals(completed, f.alice.syncEventSnapshot().size)
            f.alice.close()
            f.aliceScheduler.fireCancelled()
            assertEquals(completed, f.alice.syncEventSnapshot().size)
        }
    }

    @Test fun successfulManualSyncRestartsFallbackAndManualCancelsDebounce() {
        PairFixture().use { f ->
            f.connect()
            f.aliceScheduler.advance(500.0); f.bobScheduler.advance(500.0)
            f.alice.createPost("manual", listOf(image))
            f.alice.requestSync(); f.network.drain()
            val marks = listOf(f.alice, f.bob).map { it.syncEventSnapshot().size }
            f.aliceScheduler.advance(401.0); f.bobScheduler.advance(401.0); f.network.drain()
            assertEquals(marks, listOf(f.alice, f.bob).map { it.syncEventSnapshot().size })
            f.aliceScheduler.advance(499.0); f.bobScheduler.advance(499.0); f.network.drain()
            assertTrue(listOf(f.alice, f.bob).flatMapIndexed { index, app ->
                app.syncEventSnapshot().drop(marks[index])
            }.any { it["reason"] == "periodic" })
        }
    }

    @Test fun profileEditsVisibilityAndPhotoRevisionsPropagateAndSurviveReload() {
        PairFixture().use { f ->
            f.connect()
            val original = checkNotNull(f.alice.currentProfile)
            val edited = f.alice.updateProfile("  Updated\u0085", image)
            assertEquals(original.id, edited.id)
            assertEquals(original.revision + 1, edited.revision)
            assertEquals("Updated", edited.bio)
            assertTrue(verifyProfile(edited))
            f.alice.updatePostVisibility(PostVisibility.FRIENDS_OF_FRIENDS)
            val revision = checkNotNull(f.alice.currentProfile).revision
            f.alice.updatePostVisibility(PostVisibility.FRIENDS_OF_FRIENDS)
            assertEquals(revision, f.alice.currentProfile?.revision)
            val replacement = image + byteArrayOf(9, 8, 7)
            f.alice.updateProfile("Updated", replacement)
            assertEquals(2L, f.aliceStore.photos.values.single().revision)
            f.alice.requestSync(); f.network.drain()
            val remote = checkNotNull(f.bob.graphState.value.profiles[original.id])
            assertEquals(PostVisibility.FRIENDS_OF_FRIENDS, remote.postVisibility)
            assertEquals(f.alice.currentProfile?.revision, remote.revision)
            assertArrayEquals(replacement, f.bob.profilePhoto(original.id))
            f.alice.retryStartup()
            assertEquals(remote.revision, f.alice.currentProfile?.revision)
            assertArrayEquals(replacement, f.alice.profilePhoto(original.id))
        }
    }

    @Test fun receivedChangesForwardAcrossThreePeersWithoutEchoAndExposeIntroducers() {
        PairFixture().use { f ->
            val store = MemoryRepositories()
            val scheduler = ManualScheduler()
            val keys = object : PrivateKeyStore {
                override fun load() = ByteArray(32) { 3 }
                override fun save(seed: ByteArray) = Unit
            }
            PeersApplication(IdentityService(keys), { store.repositories }, ApplicationClock { testTime },
                f.network.transport("charlie"), scheduler).use { charlie ->
                charlie.createProfile("charlie", "Charlie")
                f.alice.updatePostVisibility(PostVisibility.FRIENDS_OF_FRIENDS)
                f.connect()
                f.bob.requestNearbyConnection("charlie"); f.network.drain()
                charlie.respondToNearbyRequest(true); f.network.drain()
                fun settle() {
                    repeat(4) {
                        f.aliceScheduler.advance(5.0); f.bobScheduler.advance(5.0); scheduler.advance(5.0)
                        f.network.drain()
                    }
                }
                settle()
                val aliceId = checkNotNull(f.alice.currentProfile).id
                val bobId = checkNotNull(f.bob.currentProfile).id
                assertEquals(2, charlie.graphState.value.distances[aliceId])
                assertEquals(listOf(bobId), charlie.introducers(aliceId).map { it.id })
                assertTrue(charlie.canViewPosts(checkNotNull(charlie.graphState.value.profiles[aliceId])))
                assertEquals(setOf(aliceId, checkNotNull(charlie.currentProfile).id),
                    f.bob.connections(bobId).map { it.id }.toSet())
                val mark = f.bob.syncEventSnapshot().size
                val post = f.alice.createPost("onward", listOf(image))
                settle()
                assertEquals(listOf(post.id), charlie.contentState.value.posts.map { it.id })
                assertTrue(f.bob.syncEventSnapshot().drop(mark).any {
                    it["endpointId"] == "charlie" && it["reason"] == "localDataChanged"
                })
                val marks = listOf(f.alice, f.bob, charlie).map { it.syncEventSnapshot().size }
                settle()
                assertEquals(marks, listOf(f.alice, f.bob, charlie).map { it.syncEventSnapshot().size })
                f.alice.updatePostVisibility(PostVisibility.FRIENDS)
                settle()
                assertTrue(charlie.contentState.value.posts.isEmpty())
                assertFalse(charlie.canViewPosts(checkNotNull(charlie.graphState.value.profiles[aliceId])))
            }
        }
    }

    private class PairFixture : AutoCloseable {
        val network = Network()
        val aliceStore = MemoryRepositories()
        val bobStore = MemoryRepositories()
        val aliceScheduler = ManualScheduler()
        val bobScheduler = ManualScheduler()
        private fun app(seed: Int, endpoint: String, store: MemoryRepositories): PeersApplication {
            val keys = object : PrivateKeyStore {
                override fun load() = ByteArray(32) { seed.toByte() }
                override fun save(seed: ByteArray) = Unit
            }
            return PeersApplication(IdentityService(keys), { store.repositories }, ApplicationClock { testTime },
                network.transport(endpoint), if (endpoint == "alice") aliceScheduler else bobScheduler)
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
                assertEquals(PeerStatus.CONNECTED, alice.peerState.value.peers.first { it.endpointId == "bob" }.status)
                assertEquals(PeerStatus.CONNECTED, bob.peerState.value.peers.first { it.endpointId == "alice" }.status)
            }
        }
        override fun close() { alice.close(); bob.close() }
    }

    private class ManualScheduler : SyncScheduler {
        private data class Entry(val time: Double, val action: () -> Unit, var cancelled: Boolean = false)
        private val entries = mutableListOf<Entry>()
        private var now = 0.0
        override fun schedule(delaySeconds: Double, action: () -> Unit): ScheduledTask {
            val entry = Entry(now + delaySeconds, action)
            entries.add(entry)
            return ScheduledTask { entry.cancelled = true }
        }
        fun fireCancelled() {
            val cancelled = entries.filter { it.cancelled }.toList()
            entries.removeAll(cancelled.toSet())
            cancelled.forEach { it.action() }
        }
        fun advance(seconds: Double) {
            val target = now + seconds
            while (true) {
                val entry = entries.filter { !it.cancelled && it.time <= target }.minByOrNull { it.time } ?: break
                entries.remove(entry); now = entry.time; entry.action()
            }
            now = target
        }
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
            var connectionRequests = 0
            override fun start(context: ByteArray) { this.context = context.copyOf() }
            override fun stop() { context = null }
            override fun disconnect(endpoint: String) { if (linked) this@Network.disconnect() }
            override fun requestConnection(endpoint: String, context: ByteArray, completion: (Exception?) -> Unit) {
                connectionRequests++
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
