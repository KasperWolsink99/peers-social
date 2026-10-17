package nl.kasperwolsink.peers.application.sync

import org.junit.Assert.*
import org.junit.Test
import nl.kasperwolsink.peers.application.domain.*

class SigningAndGraphTest {
    @Test fun postAcceptsOneThroughFivePicturesAndRejectsEmptyOrSixPictures() {
        val alice = identity(1)
        for (count in 1..5) {
            val pictures = (1..count).map { byteArrayOf(it.toByte()) }
            val post = alice.post("Gallery", pictures, testTime)
            assertEquals(count, post.images.size)
            assertTrue(verifyPost(post, alice.profile(), post.images.zip(pictures).associate { it.first.id to it.second }))
        }
        for (count in listOf(0, 6)) {
            assertThrows(IllegalArgumentException::class.java) { alice.post("Rejected", List(count) { image }, testTime) }
        }
    }

    @Test fun postSignatureBindsPictureOrderIdsAndHashesAndRequiresEveryPicture() {
        val alice = identity(1)
        val pictures = listOf(byteArrayOf(1), byteArrayOf(2))
        val post = alice.post("Gallery", pictures, testTime)
        val data = post.images.zip(pictures).associate { it.first.id to it.second }
        assertTrue(verifyPost(post, alice.profile(), data))
        assertFalse(verifyPost(post.copy(images = post.images.reversed()), alice.profile(), data))
        assertFalse(verifyPost(post.copy(images = post.images.take(1)), alice.profile(), data))
        assertFalse(verifyPost(post.copy(images = listOf(post.images[0], post.images[0])), alice.profile(), data))
        assertFalse(verifyPost(post, alice.profile(), data - post.images[1].id))
        assertFalse(verifyPost(post, alice.profile(), data + (post.images[1].id to byteArrayOf(9))))
    }

    @Test fun connectionRequiresTheAuthorsSignatureAndUnchangedApprovalFields() {
        val alice = identity(1); val bob = identity(2)
        val connection = alice.connection(bob.profileId)
        assertTrue(verifyConnection(connection, alice.profile()))
        assertFalse(verifyConnection(connection, bob.profile()))
        assertFalse(verifyConnection(connection.copy(connectedProfileId = "other"), alice.profile()))
        assertFalse(verifyConnection(connection.copy(sequence = 2), alice.profile()))
        assertFalse(verifyConnection(connection.copy(isConnected = false), alice.profile()))
        assertFalse(verifyConnection(connection.copy(formatVersion = 3), alice.profile()))
    }

    @Test fun proofBindsTheChallengeAndBothIdentities() {
        val alice = identity(1); val bob = identity(2); val eve = identity(3)
        val challenge = ByteArray(32) { 7 }
        val proof = bob.nearbyProof(challenge, alice.profileId)
        assertTrue(verifyNearbyProof(proof, challenge, alice.profileId, bob.profile()))
        assertFalse(verifyNearbyProof(proof, ByteArray(32) { 8 }, alice.profileId, bob.profile()))
        assertFalse(verifyNearbyProof(proof, challenge, eve.profileId, bob.profile()))
        assertFalse(verifyNearbyProof(proof, challenge, alice.profileId, eve.profile()))
    }

    @Test fun photoSignatureBindsRevisionAndImageHash() {
        val alice = identity(1)
        val photo = alice.photo(image, revision = 2)
        assertTrue(verifyPhoto(photo, alice.profile(), image))
        assertFalse(verifyPhoto(photo.copy(revision = 3), alice.profile(), image))
        assertFalse(verifyPhoto(photo, alice.profile(), byteArrayOf(9)))
        assertFalse(verifyProfile(alice.profile().copy(connectionCount = -1)))
    }

    @Test fun reachabilityRequiresBilateralApprovalsAndCollectsAllShortestIntroducers() {
        val users = (1..6).map(::identity)
        val profiles = users.map { it.profile() }.associateBy { it.id }
        fun edge(a: Int, b: Int) = listOf(users[a].connection(users[b].profileId), users[b].connection(users[a].profileId))
        val approvals = edge(0, 1) + edge(0, 2) + edge(1, 3) + edge(2, 3) + edge(3, 4) + edge(4, 5)
        val result = ConnectionGraph.reachability(users[0].profileId, profiles, approvals)
        assertEquals(0, result.distances[users[0].profileId])
        assertEquals(2, result.distances[users[3].profileId])
        assertEquals(3, result.distances[users[4].profileId])
        assertNull(result.distances[users[5].profileId])
        assertEquals(setOf(users[1].profileId, users[2].profileId), result.introducers[users[3].profileId])
        assertEquals(result.introducers[users[3].profileId], result.introducers[users[4].profileId])
        assertEquals(mapOf(users[0].profileId to 0), ConnectionGraph.reachability(users[0].profileId, profiles,
            listOf(users[0].connection(users[1].profileId))).distances)
        val tampered = edge(0, 1).map { if (it.profileId == users[1].profileId) it.copy(sequence = 2) else it }
        assertEquals(mapOf(users[0].profileId to 0), ConnectionGraph.reachability(users[0].profileId, profiles, tampered).distances)
        assertFalse(ContentVisibility.canView(users[3].profile(), users[0].profileId, result.distances))
        assertTrue(ContentVisibility.canView(users[3].profile(PostVisibility.FRIENDS_OF_FRIENDS), users[0].profileId, result.distances))
        assertFalse(ContentVisibility.canView(users[4].profile(PostVisibility.FRIENDS_OF_FRIENDS), users[0].profileId, result.distances))
        assertTrue(ContentVisibility.canView(users[0].profile(), users[0].profileId, emptyMap()))
    }
}
