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
import nl.kasperwolsink.peers.application.sync.IncomingBatch
import nl.kasperwolsink.peers.application.domain.ConnectionGraph
import nl.kasperwolsink.peers.application.domain.ContentVisibility
import nl.kasperwolsink.peers.application.domain.ProfileConnection
import nl.kasperwolsink.peers.application.domain.verifyPost
import nl.kasperwolsink.peers.application.domain.verifyPhoto
import nl.kasperwolsink.peers.application.sync.*

fun interface ApplicationClock { fun now(): Long }

sealed interface FeedRequest {
    data object Refresh : FeedRequest
    data class Expand(val id: String, val limit: Int) : FeedRequest
    data class More(val grouped: Boolean) : FeedRequest
    data class Reset(val sort: FeedSort) : FeedRequest
    data class Detail(val id: UUID?) : FeedRequest
}

data class FeedFailure(val request: FeedRequest, val message: String)

data class FeedGroup(val batch: SyncBatch, val count: Int, val rows: List<FeedRow>,
                     val thumbnails: List<PostImage>, val expanded: Boolean)

data class ContentState(
    val groups: Map<UUID, FeedGroup> = emptyMap(),
    val timeline: List<Post> = emptyList(),
    val feedFailure: FeedFailure? = null,
    val posts: List<Post> = emptyList(),
    val receivedAt: Map<UUID, Long> = emptyMap(),
    val sort: FeedSort = FeedSort.RECEIVED,
    val hasNewPosts: Boolean = false,
    val feedGeneration: Long = 0,
    val detail: Post? = null,
    val revision: Long = 0,
    val mediaRevision: Long = 0,
    val commentsByPost: Map<UUID, List<Comment>> = emptyMap(),
    val likeCounts: Map<UUID, Int> = emptyMap(),
    val commentLikers: Map<UUID, Set<String>> = emptyMap(),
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
) {
    fun introducersFor(profileId: String): List<Profile> {
        if ((distances[profileId] ?: 0) <= 1) return emptyList()
        return introducers[profileId].orEmpty().mapNotNull { profiles[it] }
            .sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })
    }
}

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
    private val mutableActivity = MutableStateFlow(ActivitySnapshot())
    val activity = mutableActivity.asStateFlow()

    @Synchronized
    fun markActivitySeen(id: Long) {
        if (id <= activity.value.seen) return
        storage().posts.markActivitySeen(id)
        mutableActivity.value = activity.value.copy(seen = id)
    }

    @Synchronized
    fun closePostBatch() {
        val id = activity.value.latest
        if (id > 0) storage().posts.closePostBatch(id)
    }

    private val mutableContent = MutableStateFlow(ContentState())
    val contentState: StateFlow<ContentState> = mutableContent.asStateFlow()
    private val mutableGraph = MutableStateFlow(GraphState())
    val graphState: StateFlow<GraphState> = mutableGraph.asStateFlow()
    // Only replace the committed cursor after every read for the new window succeeds.
    private data class FeedWindow(
        val rows: List<FeedRow> = emptyList(),
        val capacity: Int = 10,
        val limits: Map<String, Int> = emptyMap(),
        val members: Map<String, List<UUID>> = emptyMap(),
        val distances: Map<String, Int>? = null,
        val detailId: UUID? = null,
    )
    private var window = FeedWindow()
    private var reading = false
    private var gridAuthor: String? = null
    private var grid: List<Post> = emptyList()
    private val images = object : android.util.LruCache<PostImage, ByteArray>(12 * 1024 * 1024) {
        override fun sizeOf(key: PostImage, value: ByteArray) = value.size
    }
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
        override fun applyRecords(records: List<SyncRecord>, photoData: ByteArray?, incoming: IncomingBatch) = syncApply {
            syncData().applyRecords(records, photoData, checkNotNull(currentProfile), incoming)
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
        mutableActivity.value = ActivitySnapshot()
        mutableContent.value = ContentState()
        mutableGraph.value = GraphState()
        try {
            repositories?.close()
            repositories = null
            val storage = makeRepositories().also { repositories = it }
            window = FeedWindow()
            reading = false
            images.evictAll()
            gridAuthor = null
            grid = emptyList()
            mutableContent.value = ContentState(sort = storage.posts.sort)
            val profile = storage.profiles.loadCurrent()
            if (profile != null) {
                check(verifyProfile(profile)) { "The saved profile has an invalid signature." }
                check(identityService.load()?.profileId == profile.id) { "The profile signing key is unavailable." }
            }
            mutableState.value = profile?.let { ProfileState.Ready(it) } ?: ProfileState.NeedsProfile()
            if (profile != null) {
                refreshConnectionCount()
                // A feed read failure is recoverable without reopening the identity or database.
                runCatching { reloadContent() }
                syncEngine.start(checkNotNull(currentProfile), identity())
            }
        } catch (error: Exception) {
            mutableState.value = ProfileState.Failed(error.message ?: "Could not load the profile.")
        }
    }

    @Synchronized
    fun createProfile(
        username: String, name: String, bio: String = "",
        postVisibility: PostVisibility = PostVisibility.NEW_PROFILE_DEFAULT, image: ByteArray? = null,
    ): Profile {
        if (currentProfile != null) throw ProfileAlreadyExists()
        check(profileState.value is ProfileState.NeedsProfile) { "The application is unavailable." }
        try {
            if (!TextLimit.USERNAME.accepts(username) || !TextLimit.NAME.accepts(name) || !TextLimit.BIO.accepts(bio)) {
                throw ContentRejected(ContentRejection.INVALID_PROFILE, "Provide a username and name within the profile text limits.")
            }
            val preparedImage = image?.also { ImagePolicy.requirePrepared(it, ImagePolicy.Frame.PROFILE) }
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
        val preparedImage = newImageData?.also { ImagePolicy.requirePrepared(it, ImagePolicy.Frame.PROFILE) }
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
    private fun syncData() = SyncDataService(storage(), clock)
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
    fun createPost(description: String, images: List<ByteArray>, createdAt: Long? = null): Post = contentAction {
        val signer = identity()
        require(images.size in 1..nl.kasperwolsink.peers.application.domain.MAX_POST_IMAGES) { "Choose between one and five pictures." }
        if (!TextLimit.DESCRIPTION.accepts(description)) {
            throw ContentRejected(ContentRejection.INVALID_DESCRIPTION, "Description exceeds ${TextLimit.DESCRIPTION.maximum} characters.")
        }
        val preparedImages = images.onEach { ImagePolicy.requirePrepared(it, ImagePolicy.Frame.POST) }
        val post = signer.post(description.trimInput(), preparedImages,
            checkNotNull(currentProfile).postVisibility, createdAt ?: clock.now())
        try {
            post.images.zip(preparedImages).forEach { (image, data) -> storage().posts.saveImage(image, data) }
            storage().posts.save(post, post.createdAt)
        } catch (error: Exception) {
            runCatching { storage().posts.removeUnusedImages() }
            throw error
        }
        // The post is durable. A failed refresh must never ask the composer to save it again.
        syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
        runCatching { reloadContent() }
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
    fun toggleLike(postId: UUID, commentId: UUID? = null): Boolean = contentAction {
        val signer = identity()
        requirePost(postId)
        if (commentId != null && storage().interactions.comment(commentId)?.postId != postId) {
            throw ContentRejected(ContentRejection.NOT_FOUND, "Comment not found.")
        }
        val previous = storage().interactions.loadLikes(postId).firstOrNull {
            it.commentId == commentId && it.profileId == signer.profileId
        }
        val liked = previous?.isLiked != true
        storage().interactions.save(signer.like(postId, liked, Math.addExact(previous?.sequence ?: 0L, 1L), commentId))
        reloadContent()
        syncEngine.requestSync(SyncReason.LOCAL_DATA_CHANGED)
        liked
    }

    private fun requirePost(id: UUID): Post = storage().posts.row(id)?.post?.takeIf(::visible)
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
        val comment = storage().interactions.comment(id)?.also { requirePost(it.postId) }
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
    fun reloadContent(): Unit = feedAction(FeedRequest.Refresh) {
        val profile = checkNotNull(currentProfile) { "Create a profile first." }
        val storage = storage()
        val profiles = storage.profiles.loadProfiles().associateBy { it.id }
        val connections = storage.connections.loadConnections()
        val reachability = ConnectionGraph.reachability(profile.id, profiles, connections)
        val adjacency = ConnectionGraph.adjacency(profiles, connections)
        val photos = storage.photos.loadPhotos().mapNotNull { photo ->
            val author = profiles[photo.profileId]
            val cached = mutableGraph.value.profilePhotos[photo.profileId]?.takeIf { PostImage(photo.imageHash).matches(it) }
            (cached ?: storage.photos.loadImage(photo.profileId))?.takeIf { author != null && verifyPhoto(photo, author, it) }
                ?.let { photo.profileId to it }
        }.toMap()
        mutableGraph.value = GraphState(profiles, photos, reachability.distances.filterValues { it == 1 }.keys,
            profiles.keys.associateWith { adjacency[it].orEmpty() }, reachability.distances, reachability.introducers)
        reconcile()
    }

    private fun visible(post: Post): Boolean {
        val graph = mutableGraph.value
        val author = graph.profiles[post.posterId] ?: return false
        return ContentVisibility.permits(post, graph.distances[post.posterId]) && verifyPost(post, author)
    }

    // Advance past rejected rows too. A short physical page is the only end marker.
    private fun page(sort: FeedSort, after: FeedRow?, count: Int, author: String? = null, skipBatch: String? = null): List<FeedRow> {
        val result = mutableListOf<FeedRow>()
        var cursor = after
        while (result.size < count) {
            val limit = minOf(10, count - result.size)
            val rows = storage().posts.page(sort, cursor, limit, author, skipBatch)
            for (row in rows) if (visible(row.post)) result.add(row)
            if (rows.size < limit) break
            cursor = rows.last()
        }
        return result
    }

    @Synchronized
    fun profilePosts(id: String): List<Post> {
        if (gridAuthor != id) {
            grid = page(FeedSort.CREATED, null, Int.MAX_VALUE, id).map { it.post }
            gridAuthor = id
        }
        return grid
    }

    @Synchronized
    fun closeGrid(id: String) {
        if (gridAuthor == id) {
            gridAuthor = null
            grid = emptyList()
        }
    }

    @Synchronized
    fun image(image: PostImage): ByteArray? = images.get(image)
        ?: storage().posts.loadImage(image)?.also { images.put(image, it) }

    @Synchronized
    fun trackReading(value: Boolean) {
        if (!value && mutableContent.value.hasNewPosts) showNewPosts() else reading = value
    }

    @Synchronized
    fun retryFeed() {
        when (val request = mutableContent.value.feedFailure?.request) {
            FeedRequest.Refresh, null -> reloadContent()
            is FeedRequest.Expand -> expandBatch(request.id, request.limit)
            is FeedRequest.More -> more(grouped = request.grouped)
            is FeedRequest.Reset -> resetFeed(request.sort)
            is FeedRequest.Detail -> showDetail(request.id)
        }
    }

    @Synchronized
    fun dismissFeedFailure() {
        mutableContent.value = mutableContent.value.copy(feedFailure = null)
    }

    private inline fun feedAction(request: FeedRequest, action: () -> Unit) {
        try {
            action()
            val state = mutableContent.value
            val pending = state.feedFailure?.request
            // A reset replaces the entire timeline. Detail navigation is independent.
            val resolved = pending == request ||
                (request is FeedRequest.Reset && (pending is FeedRequest.More || pending is FeedRequest.Reset || pending is FeedRequest.Expand)) ||
                (request is FeedRequest.Detail && pending is FeedRequest.Detail)
            if (resolved || state.error != null) {
                mutableContent.value = state.copy(error = null, feedFailure = if (resolved) null else state.feedFailure)
            }
        } catch (error: Exception) {
            val failure = FeedFailure(request, error.message ?: "Could not load posts.")
            mutableContent.value = mutableContent.value.copy(feedFailure = failure)
            throw error
        }
    }

    @Synchronized
    fun showNewPosts() {
        resetFeed(mutableContent.value.sort)
    }

    @Synchronized
    fun showDetail(id: UUID?) {
        if (window.detailId == id) {
            if (mutableContent.value.feedFailure?.request is FeedRequest.Detail) dismissFeedFailure()
            return
        }
        feedAction(FeedRequest.Detail(id)) { publish(window.copy(detailId = id)) }
    }

    @Synchronized
    fun sortFeed(sort: FeedSort) {
        if (sort != mutableContent.value.sort) resetFeed(sort)
    }

    @Synchronized
    fun expandBatch(id: String, limit: Int) {
        feedAction(FeedRequest.Expand(id, limit)) {
            val limits = if (limit <= 3) window.limits - id else window.limits + (id to limit)
            publish(window.copy(limits = limits))
        }
    }

    private fun resetFeed(sort: FeedSort) {
        feedAction(FeedRequest.Reset(sort)) {
            val first = page(sort, null, 10)
            publish(window.copy(rows = first, capacity = 10, limits = emptyMap()), sort, pending = false, reset = true)
        }
    }

    @Synchronized
    fun more(expectedTail: UUID? = null, generation: Long? = null, grouped: Boolean = false) {
        val current = mutableContent.value
        val tail = window.rows.lastOrNull()
        if (generation != null && (current.feedGeneration != generation || tail?.post?.id != expectedTail)) return
        feedAction(FeedRequest.More(grouped)) {
            val skip = tail?.batch?.id?.takeIf { grouped && current.sort == FeedSort.RECEIVED }
            val next = page(current.sort, tail, 10, skipBatch = skip)
            if (next.isEmpty()) return@feedAction
            val rows = window.rows + next
            publish(window.copy(rows = rows, capacity = rows.size))
        }
    }

    @Synchronized
    fun feedSnapshot() = window.rows

    private fun reconcile() {
        val old = window.distances.orEmpty()
        val repo = storage().posts
        val interactions = storage().interactions
        val distances = mutableGraph.value.distances
        val sort = mutableContent.value.sort
        val order = compareByDescending<FeedRow> { it.time(sort) }.thenByDescending { it.post.id.toString() }
        val changed = (old.keys + distances.keys).filter { old[it] != distances[it] }
        val deleted = interactions.deletedPosts
        val structural = window.distances == null || deleted.isNotEmpty() || changed.isNotEmpty() || repo.inserted.isNotEmpty()
        if (structural || interactions.changedInteractions.isNotEmpty()) {
            mutableActivity.value = repo.activity(distances)
        }
        if (!structural) {
            if (interactions.changedInteractions.isNotEmpty() || repo.mediaRevision != mutableContent.value.mediaRevision) {
                publish(window)
            }
            return
        }
        val feed = window.rows.toMutableList()
        val tail = feed.lastOrNull()
        var capacity = window.capacity
        val author = gridAuthor?.takeUnless { it in changed }
        var candidateGrid = when {
            author == null -> emptyList()
            deleted.isEmpty() -> grid
            else -> grid.filterNot { it.id in deleted }
        }
        if (deleted.isNotEmpty() || changed.isNotEmpty()) {
            feed.removeAll { it.post.id in deleted || (it.post.posterId in changed && !visible(it.post)) }
            // Group pagination can skip the rest of a batch. Keep an anchor
            // if every physical row for it vanished but other members remain.
            val remaining = feed.mapNotNullTo(mutableSetOf()) { it.batch?.id }
            for ((batch, members) in window.members) {
                if (batch in remaining) continue
                val replacement = members.asSequence().filterNot { it in deleted }
                    .mapNotNull { repo.row(it) }.firstOrNull { visible(it.post) } ?: continue
                feed.add(-feed.binarySearch(replacement, order) - 1, replacement)
            }
        }

        // While reading, freeze the loaded prefix. The cursor still admits older
        // arrivals. A single flag represents any number of rows above that cursor.
        var pending = mutableContent.value.hasNewPosts
        fun merge(row: FeedRow) {
            if (tail == null || order.compare(row, tail) > 0) return
            val index = feed.binarySearch(row, order)
            if (index >= 0) return
            if (reading) {
                pending = true
                return
            }
            feed.add(-index - 1, row)
            if (index == -1) capacity = 10
            if (feed.size > capacity) feed.subList(capacity, feed.size).clear()
        }
        if (tail != null || author != null) {
            for (id in repo.inserted) {
                if (pending && author == null) break
                val row = repo.row(id) ?: continue
                if (!visible(row.post)) continue
                merge(row)
                if (row.post.posterId == author) {
                    val index = candidateGrid.binarySearch(row.post, compareByDescending<Post> { it.createdAt }
                        .thenByDescending { it.id.toString() })
                    if (index < 0) candidateGrid = candidateGrid.toMutableList().apply { add(-index - 1, row.post) }
                }
            }
        }
        if (tail != null && !reading) {
            for (author in changed) {
                val distance = distances[author] ?: continue
                if (distance >= (old[author] ?: Int.MAX_VALUE)) continue
                var cursor: FeedRow? = null
                while (true) {
                    val batch = repo.page(sort, cursor, 10, author)
                    for (row in batch) if (visible(row.post)) merge(row)
                    if (batch.size < 10 || order.compare(batch.last(), tail) >= 0 ||
                        (feed.size == capacity && order.compare(batch.last(), feed.last()) >= 0)) break
                    cursor = batch.last()
                }
            }
        }
        if (feed.size < capacity) feed.addAll(page(sort, feed.lastOrNull(), capacity - feed.size))
        if (reading && (changed.isNotEmpty() || (pending && deleted.isNotEmpty()))) {
            pending = hasDeferredRows(feed, sort)
        }
        if (deleted.isNotEmpty()) repo.removeUnusedImages()
        publish(window.copy(rows = feed, capacity = capacity, distances = distances),
            structural = true, pending = pending && feed.isNotEmpty(),
            nextGrid = candidateGrid, nextAuthor = author)
        repo.inserted.clear()
        deleted.clear()
    }

    // A deletion or access change may remove the last deferred post. Stop at
    // the first difference and never read beyond the currently loaded prefix.
    private fun hasDeferredRows(feed: List<FeedRow>, sort: FeedSort): Boolean {
        var offset = 0
        while (offset < feed.size) {
            val batch = page(sort, feed.getOrNull(offset - 1), minOf(10, feed.size - offset))
            if (batch.isEmpty()) break
            for (row in batch) {
                if (row.post.id != feed[offset].post.id) return true
                offset++
            }
        }
        return false
    }

    private fun publish(
        candidate: FeedWindow, sort: FeedSort = mutableContent.value.sort, structural: Boolean = false,
        pending: Boolean = mutableContent.value.hasNewPosts, reset: Boolean = false,
        nextGrid: List<Post> = grid, nextAuthor: String? = gridAuthor,
    ) {
        val feed = candidate.rows
        val previous = mutableContent.value
        val interactions = storage().interactions
        val detailRow = candidate.detailId?.let { storage().posts.row(it)?.takeIf { visible(it.post) } }
        val detail = detailRow?.post
        // The physical page can stop anywhere in a batch. Read only member IDs
        // for its count, and hydrate the preview or requested expansion page.
        val groups = mutableMapOf<UUID, FeedGroup>()
        val timeline = mutableListOf<Post>()
        val membership = mutableMapOf<String, List<UUID>>()
        var deferred = pending
        val cached = previous.groups.values.distinctBy { it.batch.id }.flatMap { it.rows }
            .associateBy { it.post.id } + feed.associateBy { it.post.id }
        for (row in feed) {
            val batch = row.batch?.takeIf { sort == FeedSort.RECEIVED }
            if (batch == null) {
                timeline.add(row.post)
                continue
            }
            if (batch.id in membership) continue
            val old = if (reset) null else window.members[batch.id]
            var members = if (!structural && old != null) old else
                storage().posts.members(batch.id, mutableGraph.value.distances)
            // While reading, defer additions even when they fall beyond the
            // physical cursor. Deletions and access changes still take effect.
            if (reading && old != null && old != members) {
                val known = old.toHashSet()
                val retained = members.filter { it in known }
                if (retained.isNotEmpty() && retained.size < members.size) {
                    deferred = true
                    members = retained
                }
            }
            membership[batch.id] = members
            val limit = candidate.limits[batch.id] ?: 3
            val rows = members.take(if (limit == 3) 6 else limit).mapNotNull { id ->
                cached[id] ?: storage().posts.row(id)?.takeIf { visible(it.post) }
            }
            val shown = rows.take(limit)
            timeline.addAll(shown.map { it.post })
            if (members.size > 1) {
                val group = FeedGroup(batch, members.size, shown,
                    rows.drop(limit).mapNotNull { it.post.images.firstOrNull() }, limit > 3 && members.size > 3)
                shown.forEach { groups[it.post.id] = group }
            }
        }
        val ids = feed.mapTo(mutableSetOf()) { it.post.id }
        timeline.forEach { ids.add(it.id) }
        detail?.let { ids.add(it.id) }
        val comments = previous.commentsByPost.filterKeys { it in ids }.toMutableMap()
        val commentLikers = previous.commentLikers.toMutableMap()
        val counts = previous.likeCounts.filterKeys { it in ids }.toMutableMap()
        val liked = previous.likedPostIds.intersect(ids).toMutableSet()
        for (id in ids) {
            if (id in comments && id !in interactions.changedInteractions) continue
            comments[id] = interactions.loadComments(id)
            val active = interactions.loadLikes(id).filter { it.isLiked }
            val likes = active.filter { it.commentId == null }
            val byComment = active.groupBy { it.commentId }
            for (comment in comments.getValue(id)) {
                commentLikers[comment.id] = byComment[comment.id].orEmpty().mapTo(mutableSetOf()) { it.profileId }
            }
            counts[id] = likes.size
            if (likes.any { it.profileId == currentProfile?.id }) liked.add(id) else liked.remove(id)
        }
        val posts = if (feed.size == previous.posts.size && feed.indices.all { feed[it].post === previous.posts[it] }) {
            previous.posts
        } else feed.map { it.post }
        val receivedAt = buildMap {
            feed.forEach { put(it.post.id, it.receivedAt) }
            groups.values.distinctBy { it.batch.id }.forEach { group -> group.rows.forEach { put(it.post.id, it.receivedAt) } }
            detailRow?.let { put(it.post.id, it.receivedAt) }
        }
        commentLikers.keys.retainAll(comments.values.flatten().mapTo(mutableSetOf()) { it.id })
        val next = previous.copy(commentLikers = commentLikers, posts = posts, groups = groups, timeline = timeline, receivedAt = receivedAt, sort = sort, detail = detail,
            mediaRevision = storage().posts.mediaRevision,
            hasNewPosts = deferred, feedGeneration = previous.feedGeneration + (if (reset) 1 else 0),
            revision = previous.revision + (if (structural) 1 else 0), commentsByPost = comments,
            likeCounts = counts, likedPostIds = liked, error = null)

        // The preference write is the last fallible step. No reader sees a partial page.
        if (sort != previous.sort) storage().posts.sort = sort
        window = candidate.copy(members = membership)
        grid = nextGrid
        gridAuthor = nextAuthor
        if (reset || feed.isEmpty()) reading = false
        interactions.changedInteractions.clear()
        mutableContent.value = next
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
    fun nearbyForeground() = syncEngine.radioChanged("Foreground")
    fun refreshNearby() = syncEngine.refreshNearby()
    fun setNearbyVisible(value: Boolean) = syncEngine.setNearbyVisible(value)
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
