package nl.kasperwolsink.peers.application.sync

import nl.kasperwolsink.peers.application.api.ApplicationRepositories
import nl.kasperwolsink.peers.application.domain.*

/** Storage reconciliation shared by peer exchanges and Debug bundle diagnostics. */
class SyncDataService(private val repositories: ApplicationRepositories) {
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

    fun makeGraph(inventory: SyncInventory): SyncGraph = SyncGraph(
        profiles = repositories.profiles.loadProfiles().filter {
            verifyProfile(it) && (inventory.profiles[it.id]?.let { revision -> revision < it.revision } ?: true)
        },
        connections = repositories.connections.loadConnections().filter {
            inventory.connections[SyncInventory.connectionKey(it)]?.let { sequence -> sequence < it.sequence } ?: true
        },
    )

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
                author != null && ContentVisibility.permits(author, distances[post.posterId])
        }
        val postIds = posts.map { it.id }.toSet()
        val likes = repositories.interactions.loadLikes().filter {
            it.postId in postIds && (inventory.likes[SyncInventory.likeKey(it)]?.let { sequence -> sequence < it.sequence } ?: true)
        }
        val comments = repositories.interactions.loadComments().filter { it.postId in postIds && it.id !in inventory.comments }
        val profileIds = (posts.map { it.posterId } + likes.map { it.profileId } + comments.map { it.authorId } +
            deletions.map { it.authorId } + distances.keys).toSet()
        fun imageMissing(post: Post) = post.images.any { it !in inventory.images }
        return SyncBundle(
            profiles = profiles.values.filter { it.id in profileIds &&
                (inventory.profiles[it.id]?.let { revision -> revision < it.revision } ?: true) },
            posts = posts.filter { it.id !in inventory.posts || imageMissing(it) },
            images = posts.filter { verifyPost(it, profiles.getValue(it.posterId)) }.flatMap { post ->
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

    fun applyBundle(bundle: SyncBundle, currentProfile: Profile) {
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
        val storedPosts = repositories.posts.loadPosts()
        val savedPostIds = storedPosts.map { it.id }.toMutableSet()
        val acceptedPostIds = storedPosts.filter { post ->
            profiles[post.posterId]?.let { ContentVisibility.permits(it, distances[post.posterId]) } == true
        }.map { it.id }.toMutableSet()
        for (post in bundle.posts) {
            if (SyncInventory.deletionKey(DeletedEntityKind.POST, post.id, post.posterId) in deletions) continue
            val author = profiles[post.posterId] ?: continue
            if (!ContentVisibility.permits(author, distances[post.posterId])) continue
            if (!verifyPost(post, author)) continue
            val data = post.images.mapNotNull { image ->
                (images[image] ?: repositories.posts.loadImage(image))?.let { image to it }
            }.toMap()
            if (!verifyPost(post, author, data) || data.values.any { !ImagePolicy.accepts(it, ImagePolicy.Frame.POST) }) continue
            post.images.filter { it in images }.forEach { repositories.posts.saveImage(it, data.getValue(it)) }
            if (savedPostIds.add(post.id)) repositories.posts.save(post)
            acceptedPostIds.add(post.id)
        }
        val likes = repositories.interactions.loadLikes().associateBy { SyncInventory.likeKey(it) }.toMutableMap()
        for (like in bundle.likes) {
            if (like.postId !in acceptedPostIds) continue
            val author = profiles[like.profileId] ?: continue
            val key = SyncInventory.likeKey(like)
            if (!verifyLike(like, author) || likes[key]?.let { it.sequence >= like.sequence } == true) continue
            repositories.interactions.save(like)
            likes[key] = like
        }
        val comments = repositories.interactions.loadComments().map { it.id }.toMutableSet()
        for (comment in bundle.comments) {
            if (comment.postId !in acceptedPostIds || comment.id in comments ||
                SyncInventory.deletionKey(DeletedEntityKind.COMMENT, comment.id, comment.authorId) in deletions) continue
            val author = profiles[comment.authorId] ?: continue
            if (!verifyComment(comment, author)) continue
            repositories.interactions.save(comment)
            comments.add(comment.id)
        }
    }
}
