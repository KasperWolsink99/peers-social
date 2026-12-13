package nl.kasperwolsink.peers.application.api

import nl.kasperwolsink.peers.application.domain.ImagePolicy
import nl.kasperwolsink.peers.application.domain.TextLimit
import nl.kasperwolsink.peers.application.domain.trimInput
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import nl.kasperwolsink.peers.application.domain.Comment
import nl.kasperwolsink.peers.application.domain.DeletionTombstone
import nl.kasperwolsink.peers.application.domain.IdentityService
import nl.kasperwolsink.peers.application.domain.Like
import nl.kasperwolsink.peers.application.domain.Post
import nl.kasperwolsink.peers.application.domain.PostImage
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
import nl.kasperwolsink.peers.application.domain.ConnectionGraph
import nl.kasperwolsink.peers.application.domain.ContentVisibility
import nl.kasperwolsink.peers.application.domain.ProfileConnection
import nl.kasperwolsink.peers.application.domain.verifyPost
import nl.kasperwolsink.peers.application.domain.verifyPhoto
import nl.kasperwolsink.peers.application.sync.*

fun interface ApplicationClock { fun now(): Long }

data class ContentState(
    val posts: List<Post> = emptyList(),
    val postImages: Map<PostImage, ByteArray> = emptyMap(),
    val commentsByPost: Map<UUID, List<Comment>> = emptyMap(),
    val likeCounts: Map<UUID, Int> = emptyMap(),
    val likedPostIds: Set<UUID> = emptySet(),
    val error: String? = null,
)

enum class ContentRejection { NOT_FOUND, NOT_AUTHOR, INVALID_PROFILE, INVALID_DESCRIPTION, INVALID_COMMENT }
class ContentRejected(val reason: ContentRejection, message: String) : IllegalArgumentException(message)

data class StorageSnapshot(
    val posts: List<Post>, val comments: List<Comment>, val likes: List<Like>,
    val deletions: List<DeletionTombstone>, val validDeletionSignatures: Boolean,
)

data class GraphState(
    val profiles: Map<String, Profile> = emptyMap(), val profilePhotos: Map<String, ByteArray> = emptyMap(),
    val connectedProfileIds: Set<String> = emptySet(), val connectionsByProfile: Map<String, Set<String>> = emptyMap(),
    val distances: Map<String, Int> = emptyMap(), val introducers: Map<String, Set<String>> = emptyMap(),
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
    transport: PeerTransport = DisabledPeerTransport(),
    scheduler: SyncScheduler = ExecutorSyncScheduler(),
    timing: SyncTiming = SyncTiming(),
) : AutoCloseable {
    private val mutableState = MutableStateFlow<ProfileState>(ProfileState.Loading)
    val profileState: StateFlow<ProfileState> = mutableState.asStateFlow()
    private val mutableContent = MutableStateFlow(ContentState())
    val contentState: StateFlow<ContentState> = mutableContent.asStateFlow()
    private val mutableGraph = MutableStateFlow(GraphState())
    val graphState: StateFlow<GraphState> = mutableGraph.asStateFlow()
    private var repositories: ApplicationRepositories? = null
    private val syncEngine: SyncEngine = SyncEngine(transport, clock, scheduler, object : SyncMetadataStore {
        override fun lastSyncDate(profileId: String) = storage().syncMetadata.lastSyncDate(profileId)
        override fun setLastSyncDate(profileId: String, date: Long) = storage().syncMetadata.setLastSyncDate(profileId, date)
    }, object : SyncCallbacks {
        override fun isExistingConnection(profileId: String) = profileId in mutableGraph.value.connectedProfileIds
        override fun establishConnection(profile: Profile, local: ProfileConnection, remote: ProfileConnection) = syncApply {
            syncData().applyGraph(SyncGraph(listOf(profile), listOf(local, remote)))
            refreshConnectionCount()
        }
        override fun inventory(scope: InventoryScope) = syncRead { syncData().makeInventory(scope) }
        override fun data() = syncData()
        override fun applyRecords(records: List<SyncRecord>, photoData: ByteArray?) = syncApply {
            syncData().applyRecords(records, photoData, checkNotNull(currentProfile))
            refreshConnectionCount()
        }
    }, this, timing)
    val peerState: StateFlow<PeerState> = syncEngine.state
    val currentProfile: Profile? get() = (profileState.value as? ProfileState.Ready)?.profile

    private val syncEvents = ArrayDeque<Map<String, Any>>()
    private var syncEventSequence = 0L
    private fun recordSyncEvent(endpoint: String, kind: String, detail: Pair<String, Any>) {
        syncEvents.addLast(mapOf("sequence" to ++syncEventSequence, "endpointId" to endpoint,
            "kind" to kind, "timestamp" to System.nanoTime() / 1_000_000_000.0, detail))
        if (syncEvents.size > 1000) syncEvents.removeFirst()
    }
    @Synchronized
    fun syncEventSnapshot(): List<Map<String, Any>> = syncEvents.toList()
    init {
        syncEngine.didStartSync = { endpoint, reason -> recordSyncEvent(endpoint, "started", "reason" to reason.value) }
        syncEngine.didCompleteSync = { endpoint, succeeded -> recordSyncEvent(endpoint, "completed", "succeeded" to succeeded) }
        retryStartup()
    }

    @Synchronized
    fun retryStartup() {
        syncEngine.stop()
        mutableState.value = ProfileState.Loading
        mutableContent.value = ContentState()
        mutableGraph.value = GraphState()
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
            if (profile != null) {
                refreshConnectionCount()
                reloadContent()
                syncEngine.start(checkNotNull(currentProfile), identity())
            }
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
            if (!TextLimit.USERNAME.accepts(username) || !TextLimit.NAME.accepts(name) || !TextLimit.BIO.accepts(bio)) {
                throw ContentRejected(ContentRejection.INVALID_PROFILE, "Provide a username and name within the profile text limits.")
            }
            val preparedImage = image?.let { ImagePolicy.prepare(it, ImagePolicy.Frame.PROFILE) }
            val storage = checkNotNull(repositories)
            val identity = identityService.loadOrCreate()
            val profile = identity.profile(username.trimInput(), name.trimInput(),
                bio.trimInput(), postVisibility)
            storage.profiles.saveCurrent(profile)
            if (preparedImage != null) storage.photos.save(identity.photo(preparedImage), preparedImage)
            mutableState.value = ProfileState.Ready(profile)
            reloadContent()
            syncEngine.start(profile, identity)
            return profile
        } catch (error: Exception) {
            mutableState.value = ProfileState.NeedsProfile(error.message ?: "Could not create the profile.")
            throw error
        }
    }

    @Synchronized
    fun updatePostVisibility(visibility: PostVisibility): Unit = contentAction {
        val current = checkNotNull(currentProfile) { "Create a profile first." }
        if (current.postVisibility != visibility) {
            val updated = identity().profile(current.username, current.name, current.bio, visibility,
                current.connectionCount, Math.addExact(current.revision, 1L))
            storage().profiles.saveCurrent(updated)
            mutableState.value = ProfileState.Ready(updated)
            syncEngine.updateCurrentProfile(updated)
            reloadContent()
            syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
        }
    }

    @Synchronized
    fun updateProfile(bio: String, newImageData: ByteArray? = null): Profile = contentAction {
        val current = checkNotNull(currentProfile) { "Create a profile first." }
        if (!TextLimit.BIO.accepts(bio)) throw ContentRejected(ContentRejection.INVALID_PROFILE, "Bio is too long.")
        val preparedImage = newImageData?.let { ImagePolicy.prepare(it, ImagePolicy.Frame.PROFILE) }
        val signer = identity()
        val updated = signer.profile(current.username, current.name, bio.trimInput(),
            current.postVisibility, current.connectionCount, Math.addExact(current.revision, 1L))
        storage().profiles.saveCurrent(updated)
        // Publish the persisted profile even if saving its photo subsequently fails.
        mutableState.value = ProfileState.Ready(updated)
        syncEngine.updateCurrentProfile(updated)
        try {
            if (preparedImage != null) {
                val revision = storage().photos.loadPhotos().firstOrNull { it.profileId == current.id }?.revision ?: 0L
                storage().photos.save(signer.photo(preparedImage, Math.addExact(revision, 1L)), preparedImage)
            }
        } finally {
            reloadContent()
            syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
        }
        updated
    }

    private fun storage(): ApplicationRepositories = checkNotNull(repositories) { "The database is unavailable." }
    private fun syncData() = SyncDataService(storage())
    private fun <T> syncRead(action: () -> T): T? = try { action() } catch (error: Exception) {
        mutableContent.value = mutableContent.value.copy(error = error.message ?: "Could not prepare sync data.")
        null
    }
    private fun syncApply(action: () -> Unit): Boolean = try {
        action()
        reloadContent()
        true
    } catch (error: Exception) {
        // Earlier verified records may have committed; refresh even after a partial failure.
        runCatching { reloadContent() }
        mutableContent.value = mutableContent.value.copy(error = error.message ?: "Could not apply sync data.")
        false
    }
    private fun refreshConnectionCount() {
        val current = currentProfile ?: return
        val storage = storage()
        val profile = storage.profiles.loadCurrent() ?: current
        check(verifyProfile(profile) && profile.id == current.id) { "The saved current profile is invalid." }
        mutableState.value = ProfileState.Ready(profile)
        syncEngine.updateCurrentProfile(profile)
        val profiles = storage.profiles.loadProfiles().associateBy { it.id }
        val count = ConnectionGraph.adjacency(profiles, storage.connections.loadConnections())[profile.id].orEmpty().size
        if (count != profile.connectionCount) {
            val updated = identity().profile(profile.username, profile.name, profile.bio, profile.postVisibility,
                count, Math.addExact(profile.revision, 1L))
            storage.profiles.saveCurrent(updated)
            mutableState.value = ProfileState.Ready(updated)
            syncEngine.updateCurrentProfile(updated)
        }
    }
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
    fun createPost(description: String, images: List<ByteArray>): Post = contentAction {
        val signer = identity()
        require(images.size in 1..nl.kasperwolsink.peers.application.domain.MAX_POST_IMAGES) { "Choose between one and five pictures." }
        if (!TextLimit.DESCRIPTION.accepts(description)) {
            throw ContentRejected(ContentRejection.INVALID_DESCRIPTION, "Description exceeds ${TextLimit.DESCRIPTION.maximum} characters.")
        }
        val preparedImages = images.map { ImagePolicy.prepare(it, ImagePolicy.Frame.POST) }
        val post = signer.post(description.trimInput(), preparedImages,
            checkNotNull(currentProfile).postVisibility, clock.now())
        try {
            post.images.zip(preparedImages).forEach { (image, data) -> storage().posts.saveImage(image, data) }
            storage().posts.save(post)
        } catch (error: Exception) {
            runCatching { storage().posts.removeUnusedImages() }
            throw error
        }
        reloadContent()
        syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
        post
    }

    @Synchronized
    fun addComment(postId: UUID, body: String): Comment = contentAction {
        val signer = identity()
        requirePost(postId)
        val trimmed = body.trimInput()
        if (!TextLimit.COMMENT.acceptsSigned(trimmed)) throw ContentRejected(ContentRejection.INVALID_COMMENT, "Enter 1 to ${TextLimit.COMMENT.maximum} characters.")
        val comment = signer.comment(postId, trimmed, clock.now())
        storage().interactions.save(comment)
        reloadContent()
        syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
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
        syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
        liked
    }

    private fun requirePost(id: UUID): Post = mutableContent.value.posts.firstOrNull { it.id == id }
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
        syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
    }

    @Synchronized
    fun deleteComment(id: UUID): Unit = contentAction {
        val signer = identity()
        val comment = mutableContent.value.commentsByPost.values.flatten().firstOrNull { it.id == id }
            ?: throw ContentRejected(ContentRejection.NOT_FOUND, "Comment not found.")
        if (comment.authorId != signer.profileId) throw ContentRejected(ContentRejection.NOT_AUTHOR,
            "Only the author can delete this comment.")
        val deletion = signer.deletion(comment, clock.now())
        check(verifyDeletion(deletion, checkNotNull(currentProfile))) { "Invalid deletion signature." }
        storage().interactions.applyDeletion(deletion)
        reloadContent()
        syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
    }

    @Synchronized
    fun reloadContent(): Unit = contentAction {
        val profile = checkNotNull(currentProfile) { "Create a profile first." }
        val storage = storage()
        val profiles = storage.profiles.loadProfiles().associateBy { it.id }
        val connections = storage.connections.loadConnections()
        val reachability = ConnectionGraph.reachability(profile.id, profiles, connections)
        val adjacency = ConnectionGraph.adjacency(profiles, connections)
        val photos = storage.photos.loadPhotos().mapNotNull { photo ->
            val author = profiles[photo.profileId]
            storage.photos.loadImage(photo.profileId)?.takeIf { author != null && verifyPhoto(photo, author, it) }
                ?.let { photo.profileId to it }
        }.toMap()
        mutableGraph.value = GraphState(profiles, photos, reachability.distances.filterValues { it == 1 }.keys,
            profiles.keys.associateWith { adjacency[it].orEmpty() }, reachability.distances, reachability.introducers)
        val posts = storage.posts.loadPosts().filter { post ->
            profiles[post.posterId]?.let { author ->
                ContentVisibility.permits(post, reachability.distances[post.posterId]) && verifyPost(post, author)
            } == true
        }
        val postIds = posts.map { it.id }.toSet()
        val images = posts.flatMap { post -> post.images.mapNotNull { image -> storage.posts.loadImage(image)?.let { image to it } } }.toMap()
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
        checkNotNull(currentProfile) { "Create a profile first." }
        val storage = storage()
        val profiles = storage.profiles.loadProfiles().associateBy { it.id }
        val deletions = storage.interactions.loadDeletions()
        return StorageSnapshot(storage.posts.loadPosts(), storage.interactions.loadComments(),
            storage.interactions.loadLikes(), deletions, deletions.all { deletion ->
                profiles[deletion.authorId]?.let { verifyDeletion(deletion, it) } == true
            })
    }

    @Synchronized
    fun imageExists(image: PostImage): Boolean {
        checkNotNull(currentProfile) { "Create a profile first." }
        return storage().posts.loadImage(image) != null
    }

    @Synchronized
    override fun close() { syncEngine.close(); repositories?.close(); repositories = null }

    @Synchronized
    fun requestNearbyConnection(endpoint: String) = syncEngine.requestConnection(endpoint)
    @Synchronized
    fun respondToNearbyRequest(accept: Boolean) = syncEngine.respondToIncomingRequest(accept)
    @Synchronized
    fun requestSync() = syncEngine.requestSync()
    @Synchronized
    fun lastSyncDate(profileId: String) = syncEngine.lastSyncDate(profileId)
    @Synchronized
    fun isConnected(profileId: String) = profileId in mutableGraph.value.connectedProfileIds
    @Synchronized
    fun connections(profileId: String): List<Profile> = mutableGraph.value.connectionsByProfile[profileId].orEmpty()
        .mapNotNull { mutableGraph.value.profiles[it] }.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })
    @Synchronized
    fun introducers(profileId: String): List<Profile> = if ((mutableGraph.value.distances[profileId] ?: 0) <= 1) emptyList() else
        mutableGraph.value.introducers[profileId].orEmpty().mapNotNull { mutableGraph.value.profiles[it] }
            .sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })
    @Synchronized
    fun profilePhoto(profileId: String): ByteArray? = if (profileId == currentProfile?.id || profileId in mutableGraph.value.distances)
        mutableGraph.value.profilePhotos[profileId] else null

    // Thin Debug adapters will use these same production reconciliation operations.
    @Synchronized
    fun syncInventory(): SyncInventory = syncData().makeInventory(InventoryScope.Local)
    @Synchronized
    fun exportSyncBundle(recipientId: String, inventory: SyncInventory = SyncInventory()): SyncBundle =
        syncData().makeBundle(recipientId, inventory)
    @Synchronized
    fun importSyncBundle(bundle: SyncBundle): Boolean = syncApply {
        syncData().applyBundle(bundle, checkNotNull(currentProfile))
        refreshConnectionCount()
    }
}
