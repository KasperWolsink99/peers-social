package nl.kasperwolsink.peers.application.api

import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ActivityTest {
    @Test
    fun orderingGroupingAndReadBoundary() {
        val post = UUID.randomUUID()
        fun event(id: Long, kind: String, actor: String, batch: Long = 0) =
            ActivityEvent(id, kind, actor, post, batch, 1000, null)
        val events = listOf(
            event(7, "like", "a"), event(6, "comment", "b"), event(5, "post", "a", 3),
            event(4, "comment", "b"), event(3, "post", "a"), event(2, "like", "b"), event(1, "post", "a"),
        )
        val snapshot = ActivitySnapshot.group(events, 6)
        assertTrue(snapshot.unseen)
        assertEquals(listOf(7L, 6L, 5L, 4L, 3L), snapshot.items.map { it.latest.id })
        assertEquals(listOf(2, 1, 1, 1, 2), snapshot.items.map { it.count })
        assertEquals(listOf("a", "b"), snapshot.items.first().actors)
        assertEquals(listOf("a"), snapshot.items.last().actors)
        assertFalse(ActivitySnapshot.group(events, 7).unseen)
    }
}
