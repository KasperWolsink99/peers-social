package nl.kasperwolsink.peers.application.sync

import java.util.Locale
import java.util.UUID
import nl.kasperwolsink.peers.application.domain.*

internal fun UUID.wireId(): String = toString().uppercase(Locale.ROOT)

data class SyncGraph(val profiles: List<Profile> = emptyList(), val connections: List<ProfileConnection> = emptyList())
data class SyncImage(val id: UUID, val data: ByteArray)
data class SyncProfilePhoto(val photo: ProfilePhoto, val data: ByteArray)
data class SyncBundle(
    val profiles: List<Profile> = emptyList(), val posts: List<Post> = emptyList(),
    val images: List<SyncImage> = emptyList(), val profilePhotos: List<SyncProfilePhoto> = emptyList(),
    val likes: List<Like> = emptyList(), val comments: List<Comment> = emptyList(),
    val deletions: List<DeletionTombstone> = emptyList(),
)

data class SyncInventory(
    val profiles: Map<String, Long> = emptyMap(), val connections: Map<String, Long> = emptyMap(),
    val posts: Set<UUID> = emptySet(), val images: Map<UUID, ByteArray> = emptyMap(),
    val profilePhotos: Map<String, Long> = emptyMap(), val likes: Map<String, Long> = emptyMap(),
    val comments: Set<UUID> = emptySet(), val deletions: Map<String, Long> = emptyMap(),
) {
    fun include(graph: SyncGraph): SyncInventory = copy(
        profiles = profiles.toMutableMap().apply {
            for (profile in graph.profiles) this[profile.id] = maxOf(this[profile.id] ?: 0L, profile.revision)
        },
        connections = connections.toMutableMap().apply {
            for (connection in graph.connections) {
                val key = connectionKey(connection)
                this[key] = maxOf(this[key] ?: 0L, connection.sequence)
            }
        },
    )

    // ByteArray uses reference equality; inventories must compare actual hashes.
    private fun equalityFields(): List<Any> = listOf(profiles, connections, posts,
        images.mapValues { it.value.toList() }, profilePhotos, likes, comments, deletions)
    override fun equals(other: Any?): Boolean = other is SyncInventory && equalityFields() == other.equalityFields()
    override fun hashCode(): Int = equalityFields().hashCode()

    companion object {
        fun connectionKey(value: ProfileConnection) = "${value.profileId}:${value.connectedProfileId}"
        fun likeKey(value: Like) = "${value.postId.wireId()}:${value.profileId}"
        fun deletionKey(value: DeletionTombstone) = deletionKey(value.entityKind, value.entityId, value.authorId)
        fun deletionKey(kind: DeletedEntityKind, id: UUID, author: String) = "${kind.value}:${id.wireId()}:$author"
    }
}
