package nl.kasperwolsink.peers.application.api

import nl.kasperwolsink.peers.application.domain.Profile
import nl.kasperwolsink.peers.application.domain.ProfilePhoto
import nl.kasperwolsink.peers.application.domain.Post
import nl.kasperwolsink.peers.application.domain.Comment
import nl.kasperwolsink.peers.application.domain.Like
import nl.kasperwolsink.peers.application.domain.DeletionTombstone
import java.util.UUID

interface ProfileRepository {
    fun loadCurrent(): Profile?
    fun saveCurrent(profile: Profile)
}

interface ProfilePhotoRepository {
    fun save(photo: ProfilePhoto, image: ByteArray)
    fun loadImage(profileId: String): ByteArray?
}

interface PostRepository {
    fun loadPosts(): List<Post>
    fun save(post: Post)
    fun saveImage(id: UUID, image: ByteArray)
    fun loadImage(id: UUID): ByteArray?
    fun removeUnusedImages()
}

interface InteractionRepository {
    fun loadComments(): List<Comment>
    fun loadLikes(): List<Like>
    fun loadDeletions(): List<DeletionTombstone>
    fun save(comment: Comment)
    fun save(like: Like)
    /** Caller verifies signatures. Storage applies the record and cleanup atomically. */
    fun applyDeletion(deletion: DeletionTombstone)
}

class ApplicationRepositories(
    val profiles: ProfileRepository,
    val photos: ProfilePhotoRepository,
    val posts: PostRepository,
    val interactions: InteractionRepository,
    private val closeStorage: () -> Unit,
) : AutoCloseable {
    override fun close() = closeStorage()
}
