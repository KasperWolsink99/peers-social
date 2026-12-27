package nl.kasperwolsink.peers.application

import java.util.UUID
import nl.kasperwolsink.peers.application.domain.*
import nl.kasperwolsink.peers.application.sync.*
import org.junit.Assert.*
import org.junit.Test

class CommentLikeTest {
    private val signer = SigningIdentity(ByteArray(32))
    private val post = UUID.randomUUID()
    private val comment = UUID.randomUUID()

    @Test
    fun signatureBindsCommentAndPostAcrossWireRoundTrip() {
        val author = signer.profile("alice", "Alice", "", PostVisibility.FRIENDS)
        val like = signer.like(post, true, 1, comment)
        val decoded = SyncCodec.decodeBundle(SyncCodec.encodeBundle(SyncBundle(likes = listOf(like)))).likes.single()
        assertEquals(comment, decoded.commentId)
        assertTrue(verifyLike(decoded, author))
        assertFalse(verifyLike(decoded.copy(commentId = null), author))
        assertFalse(verifyLike(decoded.copy(commentId = UUID.randomUUID()), author))
        assertFalse(verifyLike(decoded.copy(postId = UUID.randomUUID()), author))
    }

    @Test
    fun unlikeSupersedesOnlyTheSameCommentAndProfile() {
        val unlike = signer.like(post, false, 2, comment)
        val local = SyncInventory(likes = mapOf(SyncInventory.likeKey(unlike) to 2L))
        fun missing(like: Like) = SyncRecord.Reaction(like).info.missingFrom(local)
        assertFalse(missing(signer.like(post, true, 1, comment)))
        assertFalse(missing(unlike))
        assertTrue(missing(signer.like(post, true, 3, comment)))
        assertTrue(missing(signer.like(post, true, 1)))
        assertTrue(missing(signer.like(post, true, 1, UUID.randomUUID())))
        assertTrue(missing(SigningIdentity(ByteArray(32) { 1 }).like(post, true, 1, comment)))
    }
}
