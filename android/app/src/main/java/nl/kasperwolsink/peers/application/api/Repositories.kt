package nl.kasperwolsink.peers.application.api

import nl.kasperwolsink.peers.application.domain.Profile
import nl.kasperwolsink.peers.application.domain.ProfilePhoto
import nl.kasperwolsink.peers.application.domain.Post
import nl.kasperwolsink.peers.application.domain.PostImage
import nl.kasperwolsink.peers.application.domain.Comment
import nl.kasperwolsink.peers.application.domain.Like
import nl.kasperwolsink.peers.application.domain.DeletionTombstone
import nl.kasperwolsink.peers.application.domain.ProfileConnection
import nl.kasperwolsink.peers.application.sync.SyncMetadataStore

interface ProfileRepository {
    fun loadCurrent(): Profile?
    fun loadProfiles(): List<Profile>
    fun save(profile: Profile)
    fun saveCurrent(profile: Profile)
}

interface ProfilePhotoRepository {
    fun loadPhotos(): List<ProfilePhoto>
    fun save(photo: ProfilePhoto, image: ByteArray)
    fun loadImage(profileId: String): ByteArray?
}

interface ConnectionRepository {
    fun loadConnections(): List<ProfileConnection>
    fun save(connection: ProfileConnection)
}

interface PostRepository {
    fun loadPosts(): List<Post>
    fun save(post: Post)
    fun saveImage(image: PostImage, data: ByteArray)
    fun loadImage(image: PostImage): ByteArray?
    fun stageImage(image: PostImage, data: ByteArray)
    fun stagedImage(image: PostImage): ByteArray?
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
    val connections: ConnectionRepository,
    val syncMetadata: SyncMetadataStore,
    private val closeStorage: () -> Unit,
) : AutoCloseable {
    override fun close() = closeStorage()
}
