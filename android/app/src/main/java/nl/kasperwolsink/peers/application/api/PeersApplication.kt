package nl.kasperwolsink.peers.application.api

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import nl.kasperwolsink.peers.application.domain.Comment
import nl.kasperwolsink.peers.application.domain.DeletionTombstone
import nl.kasperwolsink.peers.application.domain.IdentityService
import nl.kasperwolsink.peers.application.domain.Like
import nl.kasperwolsink.peers.application.domain.Post
import nl.kasperwolsink.peers.application.domain.PostVisibility
import nl.kasperwolsink.peers.application.domain.Profile
import nl.kasperwolsink.peers.application.domain.SigningIdentity
import nl.kasperwolsink.peers.application.domain.comment
import nl.kasperwolsink.peers.application.domain.deletion
import nl.kasperwolsink.peers.application.domain.like
import nl.kasperwolsink.peers.application.domain.post
import nl.kasperwolsink.peers.application.domain.verifyDeletion
import nl.kasperwolsink.peers.application.domain.verifyProfile
import java.util.UUID

fun interface ApplicationClock { fun now(): Long }

data class ContentState(
    val posts: List<Post> = emptyList(),
    val postImages: Map<UUID, ByteArray> = emptyMap(),
    val commentsByPost: Map<UUID, List<Comment>> = emptyMap(),
    val likeCounts: Map<UUID, Int> = emptyMap(),
    val likedPostIds: Set<UUID> = emptySet(),
    val error: String? = null,
)

enum class ContentRejection { NOT_FOUND, NOT_AUTHOR, INVALID_COMMENT }
class ContentRejected(val reason: ContentRejection, message: String) : IllegalArgumentException(message)

data class StorageSnapshot(
    val posts: List<Post>, val comments: List<Comment>, val likes: List<Like>,
    val deletions: List<DeletionTombstone>, val validDeletionSignatures: Boolean,
)

sealed interface ProfileState {
    data object Loading : ProfileState
    data class NeedsProfile(val error: String? = null) : ProfileState
    data class Ready(val profile: Profile) : ProfileState
    data class Failed(val error: String) : ProfileState
}

class ProfileAlreadyExists : IllegalStateException("This instance already has a profile.")

/** Application actions are serialized; adapters observe immutable state through StateFlow. */
class PeersApplication(
    private val identityService: IdentityService,
    private val makeRepositories: () -> ApplicationRepositories,
    private val clock: ApplicationClock = ApplicationClock { System.currentTimeMillis() },
) : AutoCloseable {
    private val mutableState = MutableStateFlow<ProfileState>(ProfileState.Loading)
    val profileState: StateFlow<ProfileState> = mutableState.asStateFlow()
    private val mutableContent = MutableStateFlow(ContentState())
    val contentState: StateFlow<ContentState> = mutableContent.asStateFlow()
    private var repositories: ApplicationRepositories? = null
    val currentProfile: Profile? get() = (profileState.value as? ProfileState.Ready)?.profile

    init { retryStartup() }

    @Synchronized
    fun retryStartup() {
        mutableState.value = ProfileState.Loading
        mutableContent.value = ContentState()
        try {
            repositories?.close()
            repositories = null
            val storage = makeRepositories().also { repositories = it }
            val profile = storage.profiles.loadCurrent()
            if (profile != null) {
                check(verifyProfile(profile)) { "The saved profile has an invalid signature." }
                check(identityService.load()?.profileId == profile.id) { "The profile signing key is unavailable." }
            }
            mutableState.value = profile?.let { ProfileState.Ready(it) } ?: ProfileState.NeedsProfile()
            if (profile != null) reloadContent()
        } catch (error: Exception) {
            mutableState.value = ProfileState.Failed(error.message ?: "Could not load the profile.")
        }
    }

    @Synchronized
    fun createProfile(
        username: String, name: String, bio: String = "",
        postVisibility: PostVisibility = PostVisibility.FRIENDS, image: ByteArray? = null,
    ): Profile {
        if (currentProfile != null) throw ProfileAlreadyExists()
        check(profileState.value is ProfileState.NeedsProfile) { "The application is unavailable." }
        try {
            val storage = checkNotNull(repositories)
            val identity = identityService.loadOrCreate()
            val profile = identity.profile(username.trimProfileWhitespace(), name.trimProfileWhitespace(),
                bio.trimProfileWhitespace(), postVisibility)
            storage.profiles.saveCurrent(profile)
            if (image != null) storage.photos.save(identity.photo(image), image)
            mutableState.value = ProfileState.Ready(profile)
            reloadContent()
            return profile
        } catch (error: Exception) {
            mutableState.value = ProfileState.NeedsProfile(error.message ?: "Could not create the profile.")
            throw error
        }
    }

    private fun storage() = checkNotNull(repositories) { "The database is unavailable." }
    private fun identity(): SigningIdentity {
        val profile = checkNotNull(currentProfile) { "Create a profile first." }
        return checkNotNull(identityService.load()) { "The signing key is unavailable." }.also {
            check(it.profileId == profile.id) { "The signing key does not match the profile." }
        }
    }

    private inline fun <T> contentAction(action: () -> T): T = try {
        val result = action()
        mutableContent.value = mutableContent.value.copy(error = null)
        result
    } catch (error: Exception) {
        mutableContent.value = mutableContent.value.copy(error = error.message ?: "Could not update content.")
        throw error
    }

    @Synchronized
    fun createPost(description: String, image: ByteArray): Post = contentAction {
        val post = identity().post(description.trimProfileWhitespace(), image, clock.now())
        storage().posts.saveImage(post.imageId, image)
        storage().posts.save(post)
        reloadContent()
        post
    }

    @Synchronized
    fun addComment(postId: UUID, body: String): Comment = contentAction {
        val signer = identity()
        requirePost(postId)
        val trimmed = body.trimProfileWhitespace()
        if (trimmed.isEmpty()) throw ContentRejected(ContentRejection.INVALID_COMMENT, "Comment must not be empty.")
        val comment = signer.comment(postId, trimmed, clock.now())
        storage().interactions.save(comment)
        reloadContent()
        comment
    }

    @Synchronized
    fun toggleLike(postId: UUID): Boolean = contentAction {
        val signer = identity()
        requirePost(postId)
        val previous = storage().interactions.loadLikes().firstOrNull {
            it.postId == postId && it.profileId == signer.profileId
        }
        val liked = previous?.isLiked != true
        storage().interactions.save(signer.like(postId, liked, Math.addExact(previous?.sequence ?: 0L, 1L)))
        reloadContent()
        liked
    }

    private fun requirePost(id: UUID): Post = storage().posts.loadPosts().firstOrNull { it.id == id }
        ?: throw ContentRejected(ContentRejection.NOT_FOUND, "Post not found.")

    @Synchronized
    fun deletePost(id: UUID): Unit = contentAction {
        val signer = identity()
        val post = requirePost(id)
        if (post.posterId != signer.profileId) throw ContentRejected(ContentRejection.NOT_AUTHOR,
            "Only the author can delete this post.")
        val deletion = signer.deletion(post, clock.now())
        check(verifyDeletion(deletion, checkNotNull(currentProfile))) { "Invalid deletion signature." }
        storage().interactions.applyDeletion(deletion)
        reloadContent()
    }

    @Synchronized
    fun deleteComment(id: UUID): Unit = contentAction {
        val signer = identity()
        val comment = storage().interactions.loadComments().firstOrNull { it.id == id }
            ?: throw ContentRejected(ContentRejection.NOT_FOUND, "Comment not found.")
        if (comment.authorId != signer.profileId) throw ContentRejected(ContentRejection.NOT_AUTHOR,
            "Only the author can delete this comment.")
        val deletion = signer.deletion(comment, clock.now())
        check(verifyDeletion(deletion, checkNotNull(currentProfile))) { "Invalid deletion signature." }
        storage().interactions.applyDeletion(deletion)
        reloadContent()
    }

    @Synchronized
    fun reloadContent(): Unit = contentAction {
        val profile = checkNotNull(currentProfile) { "Create a profile first." }
        val storage = storage()
        // Remote profiles and graph-based visibility are introduced in the sync milestone.
        val posts = storage.posts.loadPosts().filter { it.posterId == profile.id }
        val postIds = posts.map { it.id }.toSet()
        val images = posts.mapNotNull { post -> storage.posts.loadImage(post.imageId)?.let { post.imageId to it } }.toMap()
        val likes = storage.interactions.loadLikes().filter { it.postId in postIds }
        mutableContent.value = ContentState(
            posts = posts, postImages = images,
            commentsByPost = storage.interactions.loadComments().filter { it.postId in postIds }.groupBy { it.postId },
            likeCounts = likes.filter { it.isLiked }.groupingBy { it.postId }.eachCount(),
            likedPostIds = likes.filter { it.profileId == profile.id && it.isLiked }.map { it.postId }.toSet(),
        )
        storage.posts.removeUnusedImages()
    }

    @Synchronized
    fun storageSnapshot(): StorageSnapshot {
        val profile = checkNotNull(currentProfile) { "Create a profile first." }
        val storage = storage()
        val deletions = storage.interactions.loadDeletions()
        return StorageSnapshot(storage.posts.loadPosts(), storage.interactions.loadComments(),
            storage.interactions.loadLikes(), deletions, deletions.all { verifyDeletion(it, profile) })
    }

    @Synchronized
    fun imageExists(id: UUID): Boolean {
        checkNotNull(currentProfile) { "Create a profile first." }
        return storage().posts.loadImage(id) != null
    }

    @Synchronized
    override fun close() { repositories?.close(); repositories = null }
}

// Foundation whitespacesAndNewlines includes Unicode separators and NEXT LINE.
private fun String.trimProfileWhitespace() = trim {
    it.isWhitespace() || Character.isSpaceChar(it) || it == '\u0085'
}
