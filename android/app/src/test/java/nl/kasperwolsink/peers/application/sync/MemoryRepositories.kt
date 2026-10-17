package nl.kasperwolsink.peers.application.sync

import java.util.UUID
import nl.kasperwolsink.peers.application.api.*
import nl.kasperwolsink.peers.application.domain.*

/** Unit-test storage only; shared Python scenarios continue to use real SQLite and transports. */
internal class MemoryRepositories {
    val profiles = linkedMapOf<String, Profile>()
    var currentId: String? = null
    val posts = linkedMapOf<UUID, Post>()
    val images = linkedMapOf<UUID, ByteArray>()
    val photos = linkedMapOf<String, ProfilePhoto>()
    val photoImages = linkedMapOf<String, ByteArray>()
    val likes = linkedMapOf<String, Like>()
    val comments = linkedMapOf<UUID, Comment>()
    val deletions = linkedMapOf<String, DeletionTombstone>()
    val connections = linkedMapOf<String, ProfileConnection>()
    val syncDates = linkedMapOf<String, Long>()
    val repositories = ApplicationRepositories(
        profiles = object : ProfileRepository {
            override fun loadCurrent() = currentId?.let { profiles[it] }
            override fun loadProfiles() = profiles.values.toList()
            override fun save(profile: Profile) { profiles[profile.id] = profile }
            override fun saveCurrent(profile: Profile) { save(profile); currentId = profile.id }
        },
        photos = object : ProfilePhotoRepository {
            override fun loadPhotos() = photos.values.toList()
            override fun loadImage(profileId: String) = photoImages[profileId]?.copyOf()
            override fun save(photo: ProfilePhoto, image: ByteArray) { photos[photo.profileId] = photo; photoImages[photo.profileId] = image.copyOf() }
        },
        posts = object : PostRepository {
            override fun loadPosts() = posts.values.sortedByDescending { it.createdAt }
            override fun save(post: Post) {
                if (SyncInventory.deletionKey(DeletedEntityKind.POST, post.id, post.posterId) !in deletions) posts[post.id] = post
            }
            override fun saveImage(id: UUID, image: ByteArray) { images[id] = image.copyOf() }
            override fun loadImage(id: UUID) = images[id]?.copyOf()
            override fun removeUnusedImages() { images.keys.retainAll(posts.values.flatMap { it.images.map { image -> image.id } }.toSet()) }
        },
        interactions = object : InteractionRepository {
            override fun loadComments() = comments.values.sortedBy { it.createdAt }
            override fun loadLikes() = likes.values.toList()
            override fun loadDeletions() = deletions.values.toList()
            override fun save(comment: Comment) {
                if (SyncInventory.deletionKey(DeletedEntityKind.COMMENT, comment.id, comment.authorId) !in deletions) {
                    check(comment.postId in posts)
                    comments[comment.id] = comment
                }
            }
            override fun save(like: Like) {
                check(like.postId in posts)
                val key = SyncInventory.likeKey(like)
                if (likes[key]?.let { it.sequence >= like.sequence } != true) likes[key] = like
            }
            override fun applyDeletion(deletion: DeletionTombstone) {
                val key = SyncInventory.deletionKey(deletion)
                if (deletions[key]?.let { it.sequence >= deletion.sequence } == true) return
                deletions[key] = deletion
                if (deletion.entityKind == DeletedEntityKind.POST && posts[deletion.entityId]?.posterId == deletion.authorId) {
                    posts.remove(deletion.entityId)
                    comments.values.removeAll { it.postId == deletion.entityId }
                    likes.values.removeAll { it.postId == deletion.entityId }
                } else if (deletion.entityKind == DeletedEntityKind.COMMENT && comments[deletion.entityId]?.authorId == deletion.authorId) {
                    comments.remove(deletion.entityId)
                }
            }
        },
        connections = object : ConnectionRepository {
            override fun loadConnections() = connections.values.toList()
            override fun save(connection: ProfileConnection) { connections[SyncInventory.connectionKey(connection)] = connection }
        },
        syncMetadata = object : SyncMetadataStore {
            override fun lastSyncDate(profileId: String) = syncDates[profileId]
            override fun setLastSyncDate(profileId: String, date: Long) { syncDates[profileId] = date }
        },
        closeStorage = {},
    )
}

internal fun identity(seed: Int) = SigningIdentity(ByteArray(32) { seed.toByte() })
internal fun SigningIdentity.profile(visibility: PostVisibility = PostVisibility.FRIENDS, revision: Long = 1) =
    profile("user", "User", "", visibility, revision = revision)
internal const val testTime = 1_800_000_000_123L
internal val image = java.util.Base64.getDecoder().decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMwaDgAAAJUAXHIMWMAAAAAAElFTkSuQmCC")

internal class SyncPair {
    val alice = identity(1)
    val bob = identity(2)
    val source = MemoryRepositories()
    val target = MemoryRepositories()
    val outgoing = SyncDataService(source.repositories)
    val incoming = SyncDataService(target.repositories)
    init {
        val graph = SyncGraph(listOf(alice.profile(), bob.profile()), listOf(alice.connection(bob.profileId), bob.connection(alice.profileId)))
        outgoing.applyGraph(graph); incoming.applyGraph(graph)
        source.currentId = alice.profileId; target.currentId = bob.profileId
    }
    fun populate(): Pair<Post, Comment> {
        val post = alice.post("Hello", listOf(image), testTime)
        val comment = alice.comment(post.id, "Comment", testTime)
        source.repositories.posts.saveImage(post.images[0].id, image)
        source.repositories.posts.save(post)
        source.repositories.interactions.save(comment)
        source.repositories.interactions.save(alice.like(post.id, true, 1))
        return post to comment
    }
    fun transfer() = incoming.applyBundle(outgoing.makeBundle(bob.profileId, incoming.makeInventory()), bob.profile())
}
