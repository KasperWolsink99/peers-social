package nl.kasperwolsink.peers.application.api

import java.util.UUID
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

enum class FeedSort(val title: String) {
    RECEIVED("Recently received"), CREATED("Recently created")
}

// Device metadata stays outside the signed and serialized Post.
data class SyncBatch(val id: String, val started: Long)

data class FeedRow(val post: Post, val receivedAt: Long, val batch: SyncBatch? = null) {
    fun time(sort: FeedSort) = if (sort == FeedSort.RECEIVED) batch?.started ?: receivedAt else post.createdAt
}

interface PostRepository {
    fun activity(distances: Map<String, Int>): ActivitySnapshot
    fun markActivitySeen(id: Long)
    fun closePostBatch(id: Long)
    val mediaRevision: Long
    var sort: FeedSort
    val inserted: MutableSet<UUID>
    fun row(id: UUID): FeedRow?
    fun page(sort: FeedSort, after: FeedRow?, limit: Int, author: String? = null, skipBatch: String? = null): List<FeedRow>
    fun loadPosts(): List<Post>
    fun save(post: Post, receivedAt: Long, batch: SyncBatch? = null)
    fun resumeBatch(peer: String, now: Long): SyncBatch
    fun finishBatch(peer: String, now: Long)
    fun progressBatch(id: String, now: Long)
    fun members(id: String, distances: Map<String, Int>): List<UUID>
    fun saveImage(image: PostImage, data: ByteArray)
    fun loadImage(image: PostImage): ByteArray?
    fun stageImage(image: PostImage, data: ByteArray)
    fun stagedImage(image: PostImage): ByteArray?
    fun removeUnusedImages()
}

interface InteractionRepository {
    val deletedPosts: MutableSet<UUID>
    val changedInteractions: MutableSet<UUID>
    fun comment(id: UUID): Comment?
    fun loadComments(postId: UUID? = null): List<Comment>
    fun loadLikes(postId: UUID? = null): List<Like>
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
