package nl.kasperwolsink.peers.application.sync

import java.util.Locale
import java.util.UUID
import nl.kasperwolsink.peers.application.domain.*

internal fun UUID.wireId(): String = toString().uppercase(Locale.ROOT)

data class SyncGraph(val profiles: List<Profile> = emptyList(), val connections: List<ProfileConnection> = emptyList())
data class SyncImage(val hash: ByteArray, val data: ByteArray)
data class SyncProfilePhoto(val photo: ProfilePhoto, val data: ByteArray)
data class SyncBundle(
    val profiles: List<Profile> = emptyList(), val posts: List<Post> = emptyList(),
    val images: List<SyncImage> = emptyList(), val profilePhotos: List<SyncProfilePhoto> = emptyList(),
    val likes: List<Like> = emptyList(), val comments: List<Comment> = emptyList(),
    val deletions: List<DeletionTombstone> = emptyList(),
)

enum class InventoryScope { Local, Graph, Content }

data class SyncInventory(
    val profiles: Map<String, Long> = emptyMap(), val connections: Map<String, Long> = emptyMap(),
    val posts: Set<UUID> = emptySet(), val images: Set<PostImage> = emptySet(),
    val profilePhotos: Map<String, Long> = emptyMap(), val likes: Map<String, Long> = emptyMap(),
    val comments: Set<UUID> = emptySet(), val deletions: Map<String, Long> = emptyMap(),
) {
    companion object {
        fun connectionKey(value: ProfileConnection) = "${value.profileId}:${value.connectedProfileId}"
        fun likeKey(value: Like) = value.commentId?.let {
            "comment:${it.wireId()}:${value.profileId}"
        } ?: "${value.postId.wireId()}:${value.profileId}"
        fun deletionKey(value: DeletionTombstone) = deletionKey(value.entityKind, value.entityId, value.authorId)
        fun deletionKey(kind: DeletedEntityKind, id: UUID, author: String) = "${kind.value}:${id.wireId()}:$author"
    }
}

// Offers contain no bodies or image bytes. Indices always refer to the current page.
data class RecordInfo(
    val kind: String, val key: String, val version: Long, val author: String = "",
    val hashes: List<PostImage> = emptyList(),
) {
    fun missingFrom(local: SyncInventory): Boolean = when (kind) {
        "profile" -> (local.profiles[key] ?: -1) < version
        "connection" -> (local.connections[key] ?: -1) < version
        "deletion" -> (local.deletions[key] ?: -1) < version
        "post" -> "post:$key:$author" !in local.deletions &&
            (UUID.fromString(key) !in local.posts || hashes.any { it !in local.images })
        "photo" -> (local.profilePhotos[key] ?: -1) < version
        "like" -> (local.likes[key] ?: -1) < version
        "comment" -> UUID.fromString(key) !in local.comments
        else -> error("Unknown record kind.")
    }
}

sealed interface SyncRecord {
    val info: RecordInfo
    data class Person(val value: Profile) : SyncRecord {
        override val info get() = RecordInfo("profile", value.id, value.revision)
    }
    data class Edge(val value: ProfileConnection) : SyncRecord {
        override val info get() = RecordInfo("connection", SyncInventory.connectionKey(value), value.sequence)
    }
    data class Removal(val value: DeletionTombstone) : SyncRecord {
        override val info get() = RecordInfo("deletion", SyncInventory.deletionKey(value), value.sequence)
    }
    data class Publication(val value: Post) : SyncRecord {
        override val info get() = RecordInfo("post", value.id.wireId(), 0, value.posterId, value.images)
    }
    data class Photo(val value: ProfilePhoto) : SyncRecord {
        override val info get() = RecordInfo("photo", value.profileId, value.revision, hashes = listOf(PostImage(value.imageHash)))
    }
    data class Reaction(val value: Like) : SyncRecord {
        override val info get() = RecordInfo("like", SyncInventory.likeKey(value), value.sequence)
    }
    data class Reply(val value: Comment) : SyncRecord {
        override val info get() = RecordInfo("comment", value.id.wireId(), 0)
    }
}
