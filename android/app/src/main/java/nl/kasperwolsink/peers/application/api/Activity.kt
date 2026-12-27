package nl.kasperwolsink.peers.application.api

import java.util.UUID

data class ActivityEvent(
    val id: Long, val kind: String, val actor: String, val postId: UUID,
    val batch: Long, val receivedAt: Long, val comment: String?,
)

data class ActivityItem(val latest: ActivityEvent, val actors: List<String>, val count: Int)

data class ActivitySnapshot(val items: List<ActivityItem> = emptyList(), val seen: Long = 0) {
    val latest get() = items.firstOrNull()?.latest?.id ?: 0L
    val unseen get() = latest > seen

    companion object {
        // Input is newest receipt first. The first member determines each group's position.
        fun group(events: List<ActivityEvent>, seen: Long): ActivitySnapshot {
            val groups = events.groupBy {
                when (it.kind) {
                    "post" -> "posts:${it.batch}"
                    "like" -> "likes:${it.postId}"
                    else -> "comment:${it.id}"
                }
            }
            return ActivitySnapshot(groups.values.map { group ->
                ActivityItem(group.first(), group.map { it.actor }.distinct(), group.size)
            }, seen)
        }
    }
}
