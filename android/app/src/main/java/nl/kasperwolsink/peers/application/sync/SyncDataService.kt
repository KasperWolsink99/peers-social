package nl.kasperwolsink.peers.application.sync

import nl.kasperwolsink.peers.application.api.ApplicationRepositories
import nl.kasperwolsink.peers.application.api.ApplicationClock
import nl.kasperwolsink.peers.application.api.SyncBatch
import nl.kasperwolsink.peers.application.domain.*

class IncomingBatch(val peer: String, val started: Long) {
    var batch: SyncBatch? = null
}

/** Storage reconciliation shared by peer exchanges and Debug bundle diagnostics. */
class SyncDataService(private val repositories: ApplicationRepositories, private val clock: ApplicationClock) {
    private fun profiles() = repositories.profiles.loadProfiles().associateBy { it.id }

    fun makeInventory(scope: InventoryScope): SyncInventory {
        val profiles = profiles()
        val revisions = profiles.mapValues { it.value.revision }
        val connections = if (scope == InventoryScope.Content) emptyMap() else
            repositories.connections.loadConnections().associate { SyncInventory.connectionKey(it) to it.sequence }
        if (scope == InventoryScope.Graph) return SyncInventory(profiles = revisions, connections = connections)
        val posts = repositories.posts.loadPosts()
        val photos = repositories.photos.loadPhotos()
        val deletions = repositories.interactions.loadDeletions()
        return SyncInventory(
            profiles = revisions,
            connections = connections,
            posts = posts.map { it.id }.toSet(),
            images = posts.flatMap { post ->
                val author = profiles[post.posterId]
                if (author == null || !verifyPost(post, author)) emptyList() else post.images.filter { image ->
                    repositories.posts.loadImage(image) != null
                }
            }.toSet(),
            profilePhotos = photos.mapNotNull { photo ->
                val author = profiles[photo.profileId]
                val data = repositories.photos.loadImage(photo.profileId)
                if (author != null && data != null && verifyPhoto(photo, author, data)) photo.profileId to photo.revision else null
            }.toMap(),
            likes = repositories.interactions.loadLikes().associate { SyncInventory.likeKey(it) to it.sequence },
            comments = (repositories.interactions.loadComments().map { it.id } +
                deletions.filter { it.entityKind == DeletedEntityKind.COMMENT }.map { it.entityId }).toSet(),
            deletions = deletions.associate { SyncInventory.deletionKey(it) to it.sequence },
        )
    }

    fun records(recipient: String, graph: Boolean, commentLikes: Boolean = false): List<SyncRecord> = buildList {
        val authors = profiles()
        val connections = repositories.connections.loadConnections()
        if (graph) {
            authors.values.filter(::verifyProfile).forEach { add(SyncRecord.Person(it)) }
            connections.forEach { add(SyncRecord.Edge(it)) }
            return@buildList
        }
        val distances = ConnectionGraph.reachability(recipient, authors, connections).distances
        repositories.interactions.loadDeletions().forEach { add(SyncRecord.Removal(it)) }
        val ids = mutableSetOf<java.util.UUID>()
        for (post in repositories.posts.loadPosts()) {
            val author = authors[post.posterId] ?: continue
            if (ContentVisibility.permits(post, distances[author.id]) && verifyPost(post, author)) {
                ids.add(post.id)
                add(SyncRecord.Publication(post))
            }
        }
        repositories.photos.loadPhotos().filter { it.profileId in distances }.forEach { add(SyncRecord.Photo(it)) }
        val comments = repositories.interactions.loadComments().filter {
            it.postId in ids && TextLimit.COMMENT.acceptsSigned(it.body)
        }
        comments.forEach { add(SyncRecord.Reply(it)) }
        val targets = comments.mapTo(mutableSetOf()) { it.id }
        repositories.interactions.loadLikes().filter {
            it.postId in ids && (it.commentId == null || (commentLikes && it.commentId in targets))
        }.forEach { add(SyncRecord.Reaction(it)) }
    }

    // Only resolve media through a previously selected, eligible record.
    fun media(record: SyncRecord, index: Int): ByteArray? = when (record) {
        is SyncRecord.Publication -> repositories.posts.loadImage(record.value.images[index])
        is SyncRecord.Photo -> repositories.photos.loadImage(record.value.profileId)
            ?.takeIf { PostImage(record.value.imageHash).matches(it) }
        else -> error("Record has no image.")
    }

    fun hasImage(image: PostImage): Boolean = image.hash.size == 32 &&
        (repositories.posts.loadImage(image) != null || repositories.posts.stagedImage(image) != null)

    fun validatePost(post: Post, viewer: String) {
        val authors = profiles()
        val author = checkNotNull(authors[post.posterId])
        val distances = ConnectionGraph.reachability(viewer, authors, repositories.connections.loadConnections()).distances
        require(verifyPost(post, author) && ContentVisibility.permits(post, distances[author.id]))
    }

    fun stage(post: Post, index: Int, bytes: ByteArray, incoming: IncomingBatch) {
        require(ImagePolicy.accepts(bytes, ImagePolicy.Frame.POST))
        repositories.posts.stageImage(post.images[index], bytes)
        if (incoming.batch == null) {
            incoming.batch = repositories.posts.resumeBatch(incoming.peer, incoming.started)
        }
        incoming.batch?.let { repositories.posts.progressBatch(it.id, clock.now()) }
    }

    fun finishBatch(peer: String) = repositories.posts.finishBatch(peer, clock.now())

    fun applyRecords(records: List<SyncRecord>, photoData: ByteArray?, current: Profile, incoming: IncomingBatch) {
        incoming.batch?.let { repositories.posts.progressBatch(it.id, clock.now()) }
        val graph = SyncGraph(records.filterIsInstance<SyncRecord.Person>().map { it.value },
            records.filterIsInstance<SyncRecord.Edge>().map { it.value })
        if (graph.profiles.isNotEmpty() || graph.connections.isNotEmpty()) {
            applyGraph(graph)
            return
        }
        applyBundle(SyncBundle(
            posts = records.filterIsInstance<SyncRecord.Publication>().map { it.value },
            profilePhotos = records.filterIsInstance<SyncRecord.Photo>().map {
                val author = checkNotNull(profiles()[it.value.profileId])
                val data = checkNotNull(photoData)
                require(verifyPhoto(it.value, author, data) && ImagePolicy.accepts(data, ImagePolicy.Frame.PROFILE))
                SyncProfilePhoto(it.value, data)
            },
            deletions = records.filterIsInstance<SyncRecord.Removal>().map { it.value },
            likes = records.filterIsInstance<SyncRecord.Reaction>().map { it.value },
            comments = records.filterIsInstance<SyncRecord.Reply>().map { it.value },
        ), current, useStaging = true, incoming = incoming)
    }

    fun applyGraph(graph: SyncGraph) {
        val profiles = mergeProfiles(graph.profiles)
        val saved = repositories.connections.loadConnections().associateBy { SyncInventory.connectionKey(it) }.toMutableMap()
        for (connection in graph.connections) {
            val author = profiles[connection.profileId] ?: continue
            val key = SyncInventory.connectionKey(connection)
            if (!verifyConnection(connection, author) || saved[key]?.let { it.sequence >= connection.sequence } == true) continue
            repositories.connections.save(connection)
            saved[key] = connection
        }
    }

    private fun mergeProfiles(incoming: List<Profile>): Map<String, Profile> {
        val profiles = profiles().toMutableMap()
        for (profile in incoming) {
            if (!verifyProfile(profile) || profiles[profile.id]?.let { it.revision >= profile.revision } == true) continue
            repositories.profiles.save(profile)
            profiles[profile.id] = profile
        }
        return profiles
    }

    fun makeBundle(recipientId: String, inventory: SyncInventory): SyncBundle {
        val profiles = profiles()
        val distances = ConnectionGraph.reachability(recipientId, profiles, repositories.connections.loadConnections()).distances
        val deletions = repositories.interactions.loadDeletions().filter {
            inventory.deletions[SyncInventory.deletionKey(it)]?.let { sequence -> sequence < it.sequence } ?: true
        }
        val posts = repositories.posts.loadPosts().filter { post ->
            val author = profiles[post.posterId]
            SyncInventory.deletionKey(DeletedEntityKind.POST, post.id, post.posterId) !in inventory.deletions &&
                author != null && ContentVisibility.permits(post, distances[post.posterId]) && verifyPost(post, author)
        }
        val postIds = posts.map { it.id }.toSet()
        val likes = repositories.interactions.loadLikes().filter {
            it.postId in postIds && (inventory.likes[SyncInventory.likeKey(it)]?.let { sequence -> sequence < it.sequence } ?: true)
        }
        val comments = repositories.interactions.loadComments().filter {
            it.postId in postIds && it.id !in inventory.comments && TextLimit.COMMENT.acceptsSigned(it.body)
        }
        val profileIds = (posts.map { it.posterId } + likes.map { it.profileId } + comments.map { it.authorId } +
            deletions.map { it.authorId } + distances.keys).toSet()
        fun imageMissing(post: Post) = post.images.any { it !in inventory.images }
        return SyncBundle(
            profiles = profiles.values.filter { it.id in profileIds && verifyProfile(it) &&
                (inventory.profiles[it.id]?.let { revision -> revision < it.revision } ?: true) },
            posts = posts.filter { it.id !in inventory.posts || imageMissing(it) },
            images = posts.flatMap { post ->
                post.images.filter { it !in inventory.images }.mapNotNull { image ->
                    repositories.posts.loadImage(image)?.let { SyncImage(image.hash, it) }
                }
            },
            profilePhotos = repositories.photos.loadPhotos().mapNotNull { photo ->
                if (photo.profileId !in distances || inventory.profilePhotos[photo.profileId]?.let { it >= photo.revision } == true) null
                else {
                    val author = profiles[photo.profileId]
                    repositories.photos.loadImage(photo.profileId)?.takeIf { author != null && verifyPhoto(photo, author, it) }
                        ?.let { SyncProfilePhoto(photo, it) }
                }
            },
            likes = likes, comments = comments, deletions = deletions,
        )
    }

    fun applyBundle(bundle: SyncBundle, currentProfile: Profile, useStaging: Boolean = false,
                    incoming: IncomingBatch? = null) {
        val session = incoming ?: IncomingBatch("import:" + java.util.UUID.randomUUID(), clock.now())
        val profiles = mergeProfiles(bundle.profiles)
        val distances = ConnectionGraph.reachability(currentProfile.id, profiles, repositories.connections.loadConnections()).distances
        val savedPhotos = repositories.photos.loadPhotos().associateBy { it.profileId }.toMutableMap()
        for (item in bundle.profilePhotos) {
            val photo = item.photo
            val author = profiles[photo.profileId] ?: continue
            if (photo.profileId !in distances || !verifyPhoto(photo, author, item.data) || !ImagePolicy.accepts(item.data, ImagePolicy.Frame.PROFILE)) continue
            val saved = savedPhotos[photo.profileId]
            if (saved != null) {
                if (saved.revision > photo.revision) continue
                val image = repositories.photos.loadImage(photo.profileId)
                if (saved.revision == photo.revision && image != null && verifyPhoto(saved, author, image)) continue
            }
            repositories.photos.save(photo, item.data)
            savedPhotos[photo.profileId] = photo
        }
        val deletions = repositories.interactions.loadDeletions().associate { SyncInventory.deletionKey(it) to it.sequence }.toMutableMap()
        for (deletion in bundle.deletions) {
            val key = SyncInventory.deletionKey(deletion)
            val author = profiles[deletion.authorId] ?: continue
            if (deletions[key]?.let { it >= deletion.sequence } == true || !verifyDeletion(deletion, author)) continue
            repositories.interactions.applyDeletion(deletion)
            deletions[key] = deletion.sequence
        }
        val images = bundle.images.associate { PostImage(it.hash) to it.data }
        val interactionIds = (bundle.likes.map { it.postId } + bundle.comments.map { it.postId }).toSet()
        val storedPosts = (interactionIds + bundle.posts.map { it.id }).mapNotNull { repositories.posts.row(it)?.post }
        val savedSignatures = storedPosts.associate { it.id to it.signature }.toMutableMap()
        val acceptedPostIds = storedPosts.filter { post ->
            post.id in interactionIds && ContentVisibility.permits(post, distances[post.posterId]) &&
                profiles[post.posterId]?.let { verifyPost(post, it) } == true
        }.map { it.id }.toMutableSet()
        for (post in bundle.posts) {
            if (SyncInventory.deletionKey(DeletedEntityKind.POST, post.id, post.posterId) in deletions) continue
            val author = profiles[post.posterId] ?: continue
            // A repeated record may repair missing media, but cannot redefine a saved post.
            if (savedSignatures[post.id]?.contentEquals(post.signature) == false) continue
            if (!ContentVisibility.permits(post, distances[post.posterId])) continue
            if (!verifyPost(post, author)) continue
            // Validate one file at a time, keeping incomplete galleries out of the feed.
            if (!post.images.all { image ->
                val bytes = images[image] ?: repositories.posts.loadImage(image)
                    ?: if (useStaging) repositories.posts.stagedImage(image) else null
                bytes != null && image.matches(bytes) && ImagePolicy.accepts(bytes, ImagePolicy.Frame.POST)
            }) continue
            for (image in post.images.distinct()) {
                val bytes = images[image] ?: if (useStaging) repositories.posts.stagedImage(image) else null
                if (bytes != null) repositories.posts.saveImage(image, bytes)
            }
            if (savedSignatures.put(post.id, post.signature) == null) {
                val own = post.posterId == currentProfile.id
                if (!own && session.batch == null) {
                    session.batch = repositories.posts.resumeBatch(session.peer, session.started)
                    if (incoming == null) finishBatch(session.peer)
                }
                repositories.posts.save(post, if (own) post.createdAt else clock.now(), if (own) null else session.batch)
            }
            acceptedPostIds.add(post.id)
        }
        for (comment in bundle.comments) {
            if (comment.postId !in acceptedPostIds || repositories.interactions.comment(comment.id) != null ||
                SyncInventory.deletionKey(DeletedEntityKind.COMMENT, comment.id, comment.authorId) in deletions) continue
            val author = profiles[comment.authorId] ?: continue
            if (!verifyComment(comment, author)) continue
            repositories.interactions.save(comment)
        }
        val likes = bundle.likes.map { it.postId }.toSet().flatMap { repositories.interactions.loadLikes(it) }
            .associateBy { SyncInventory.likeKey(it) }.toMutableMap()
        for (like in bundle.likes) {
            if (like.postId !in acceptedPostIds) continue
            if (like.commentId != null && repositories.interactions.comment(like.commentId)?.postId != like.postId) continue
            val author = profiles[like.profileId] ?: continue
            val key = SyncInventory.likeKey(like)
            if (!verifyLike(like, author) || likes[key]?.let { it.sequence >= like.sequence } == true) continue
            repositories.interactions.save(like)
            likes[key] = like
        }
    }
}
