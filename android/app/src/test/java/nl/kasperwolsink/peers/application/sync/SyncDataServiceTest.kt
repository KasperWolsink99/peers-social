package nl.kasperwolsink.peers.application.sync

import java.util.UUID
import org.junit.Assert.*
import org.junit.Test
import nl.kasperwolsink.peers.application.domain.*

@org.junit.runner.RunWith(org.robolectric.RobolectricTestRunner::class)
@org.robolectric.annotation.Config(sdk = [28])
@org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
class SyncDataServiceTest {
    @Test fun galleryTransfersInOrderAndRepairsOnlyTheMissingPicture() {
        val pair = SyncPair()
        val pictures = (1..5).map { image + byteArrayOf(it.toByte()) }
        val post = pair.alice.post("Gallery", pictures, testTime)
        pair.source.repositories.posts.save(post)
        post.images.zip(pictures).forEach { (image, data) -> pair.source.repositories.posts.saveImage(image.id, data) }
        val bundle = pair.outgoing.makeBundle(pair.bob.profileId, SyncInventory())
        pair.incoming.applyBundle(bundle.copy(images = bundle.images.dropLast(1)), pair.bob.profile())
        assertTrue(pair.target.posts.isEmpty())
        assertTrue(pair.target.images.isEmpty())
        pair.incoming.applyBundle(bundle, pair.bob.profile())
        assertEquals(post.images.map { it.id }, pair.target.posts.getValue(post.id).images.map { it.id })
        post.images.zip(pictures).forEach { (image, data) -> assertArrayEquals(data, pair.target.images[image.id]) }
        val missing = post.images[2]
        pair.target.images.remove(missing.id)
        val repair = pair.outgoing.makeBundle(pair.bob.profileId, pair.incoming.makeInventory())
        assertEquals(listOf(missing.id), repair.images.map { it.id })
        pair.incoming.applyBundle(repair, pair.bob.profile())
        assertArrayEquals(pictures[2], pair.target.images[missing.id])
        val unchanged = pair.outgoing.makeBundle(pair.bob.profileId, pair.incoming.makeInventory())
        assertTrue(unchanged.posts.isEmpty() && unchanged.images.isEmpty())
    }

    @Test fun signedNonImageContentIsSkippedWithoutDroppingValidContent() {
        val pair = SyncPair()
        val (valid, _) = pair.populate()
        val bytes = "not an image".toByteArray()
        val invalid = pair.alice.post("Invalid image", listOf(bytes), testTime)
        val photo = pair.alice.photo(bytes)
        val bundle = pair.outgoing.makeBundle(pair.bob.profileId, SyncInventory())
        pair.incoming.applyBundle(bundle.copy(
            posts = bundle.posts + invalid,
            images = bundle.images + SyncImage(invalid.images.single().id, bytes),
            profilePhotos = listOf(SyncProfilePhoto(photo, bytes))
        ), pair.bob.profile())
        assertEquals(setOf(valid.id), pair.target.posts.keys)
        assertFalse(invalid.images.single().id in pair.target.images)
        assertTrue(pair.target.photos.isEmpty())
        assertTrue(pair.alice.profileId in pair.target.profiles)
    }

    @Test fun unchangedInventoryOmitsContentAndCorruptImagesAreRepairedAtTheSameRevision() {
        val pair = SyncPair()
        val (post, _) = pair.populate()
        pair.source.repositories.photos.save(pair.alice.photo(image), image)
        pair.transfer()
        val unchanged = pair.outgoing.makeBundle(pair.bob.profileId, pair.incoming.makeInventory())
        assertTrue(unchanged.posts.isEmpty() && unchanged.images.isEmpty() && unchanged.profilePhotos.isEmpty())
        assertTrue(unchanged.likes.isEmpty() && unchanged.comments.isEmpty() && unchanged.profiles.isEmpty())
        assertEquals(pair.incoming.makeInventory(), pair.incoming.makeInventory())
        pair.target.images[post.images[0].id] = byteArrayOf(0)
        pair.target.photoImages.remove(pair.alice.profileId)
        val inventory = pair.incoming.makeInventory()
        assertFalse(post.images[0].id in inventory.images)
        assertFalse(pair.alice.profileId in inventory.profilePhotos)
        val repair = pair.outgoing.makeBundle(pair.bob.profileId, inventory)
        assertEquals(listOf(post.id), repair.posts.map { it.id })
        assertEquals(1, repair.profilePhotos.size)
        pair.incoming.applyBundle(repair, pair.bob.profile())
        assertArrayEquals(image, pair.target.images[post.images[0].id])
        assertArrayEquals(image, pair.target.photoImages[pair.alice.profileId])
        assertEquals(1, pair.target.posts.size)
    }

    @Test fun interactionsTransferWithoutResendingPostsAndOlderLikesCannotReplaceNewerOnes() {
        val pair = SyncPair(); val (post, _) = pair.populate()
        val stale = pair.outgoing.makeBundle(pair.bob.profileId, SyncInventory())
        pair.transfer()
        pair.source.repositories.interactions.save(pair.alice.like(post.id, false, 2))
        val delta = pair.outgoing.makeBundle(pair.bob.profileId, pair.incoming.makeInventory())
        assertTrue(delta.posts.isEmpty() && delta.images.isEmpty())
        assertEquals(listOf(2L), delta.likes.map { it.sequence })
        pair.incoming.applyBundle(delta, pair.bob.profile())
        pair.incoming.applyBundle(stale, pair.bob.profile())
        assertEquals(1, pair.target.likes.size)
        assertEquals(2L, pair.target.likes.values.single().sequence)
        assertFalse(pair.target.likes.values.single().isLiked)
        assertEquals(1, pair.target.comments.size)
    }

    @Test fun deletionBeforeOrAfterContentIsIdempotentAndPreventsResurrection() {
        for (kind in DeletedEntityKind.entries) for (contentFirst in listOf(false, true)) {
            val pair = SyncPair(); val (post, comment) = pair.populate()
            val stale = pair.outgoing.makeBundle(pair.bob.profileId, SyncInventory())
            if (contentFirst) pair.transfer()
            val deletion = if (kind == DeletedEntityKind.POST) pair.alice.deletion(post, testTime + 100)
                else pair.alice.deletion(comment, testTime + 100)
            val bundle = SyncBundle(deletions = listOf(deletion))
            pair.incoming.applyBundle(bundle, pair.bob.profile())
            pair.incoming.applyBundle(stale, pair.bob.profile())
            pair.incoming.applyBundle(bundle, pair.bob.profile())
            assertEquals(1, pair.target.deletions.size)
            assertTrue(pair.target.comments.isEmpty())
            if (kind == DeletedEntityKind.POST) { assertTrue(pair.target.posts.isEmpty()); assertTrue(pair.target.likes.isEmpty()) }
            else { assertEquals(1, pair.target.posts.size); assertEquals(1, pair.target.likes.size) }
            if (kind == DeletedEntityKind.COMMENT) assertTrue(comment.id in pair.incoming.makeInventory().comments)
        }
    }

    @Test fun tamperedTombstonesCannotRemoveOrSuppressPostsOrComments() {
        for (kind in DeletedEntityKind.entries) for (contentFirst in listOf(false, true)) for (field in 0..2) {
            val pair = SyncPair(); val (post, comment) = pair.populate()
            if (contentFirst) pair.transfer()
            val valid = if (kind == DeletedEntityKind.POST) pair.alice.deletion(post, testTime) else pair.alice.deletion(comment, testTime)
            val invalid = when (field) {
                0 -> valid.copy(entityId = UUID.randomUUID())
                1 -> valid.copy(authorId = pair.bob.profileId)
                else -> valid.copy(deletedAt = testTime + 1)
            }
            pair.incoming.applyBundle(SyncBundle(deletions = listOf(invalid)), pair.bob.profile())
            pair.transfer()
            assertTrue(pair.target.deletions.isEmpty())
            assertEquals(setOf(post.id), pair.target.posts.keys)
            assertEquals(setOf(comment.id), pair.target.comments.keys)
        }
    }

    @Test fun graphMergesOnlyNewerSignedProfilesAndConnections() {
        val pair = SyncPair()
        val updated = pair.alice.profile(PostVisibility.FRIENDS_OF_FRIENDS, revision = 2)
        val revoked = pair.alice.connection(pair.bob.profileId, isConnected = false, sequence = 2)
        pair.incoming.applyGraph(SyncGraph(listOf(updated), listOf(revoked)))
        pair.incoming.applyGraph(SyncGraph(listOf(pair.alice.profile()), listOf(pair.alice.connection(pair.bob.profileId))))
        pair.incoming.applyGraph(SyncGraph(listOf(updated.copy(bio = "tampered", revision = 3)), listOf(revoked.copy(isConnected = true, sequence = 3))))
        assertEquals(2L, pair.target.profiles.getValue(pair.alice.profileId).revision)
        assertEquals(PostVisibility.FRIENDS_OF_FRIENDS, pair.target.profiles.getValue(pair.alice.profileId).postVisibility)
        assertFalse(pair.target.connections.getValue(SyncInventory.connectionKey(revoked)).isConnected)
        assertNull(ConnectionGraph.reachability(pair.bob.profileId, pair.target.profiles, pair.target.connections.values.toList()).distances[pair.alice.profileId])
    }

    @Test fun outgoingAndIncomingContentRespectVisibilityAndRejectBadSignaturesOrImages() {
        val pair = SyncPair(); val (post, comment) = pair.populate()
        val eve = identity(3)
        val graph = SyncGraph(listOf(eve.profile()), listOf(pair.alice.connection(eve.profileId), eve.connection(pair.alice.profileId)))
        pair.outgoing.applyGraph(graph); pair.incoming.applyGraph(graph)
        val hidden = eve.post("Friends only", listOf(image), testTime)
        pair.source.repositories.posts.save(hidden); pair.source.repositories.posts.saveImage(hidden.images[0].id, image)
        val bundle = pair.outgoing.makeBundle(pair.bob.profileId, SyncInventory())
        assertFalse(hidden.id in bundle.posts.map { it.id })
        pair.incoming.applyBundle(SyncBundle(posts = listOf(hidden, post.copy(description = "tampered")),
            images = listOf(SyncImage(hidden.images[0].id, image), SyncImage(post.images[0].id, image))), pair.bob.profile())
        assertTrue(pair.target.posts.isEmpty())
        pair.incoming.applyBundle(bundle.copy(images = bundle.images.map { it.copy(data = byteArrayOf(0)) }), pair.bob.profile())
        assertTrue(pair.target.posts.isEmpty())
        pair.transfer()
        pair.incoming.applyBundle(SyncBundle(comments = listOf(comment.copy(id = UUID.randomUUID(), body = "tampered")),
            likes = listOf(pair.alice.like(post.id, false, 2).copy(isLiked = true))), pair.bob.profile())
        assertEquals(1, pair.target.comments.size)
        assertEquals(1L, pair.target.likes.values.single().sequence)
    }
}
