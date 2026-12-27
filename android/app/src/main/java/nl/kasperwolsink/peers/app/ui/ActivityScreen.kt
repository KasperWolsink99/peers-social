package nl.kasperwolsink.peers.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.WeekFields
import java.util.Locale
import nl.kasperwolsink.peers.application.api.ActivityItem
import nl.kasperwolsink.peers.application.api.GraphState

@Composable
fun ActivityScreen(items: List<ActivityItem>, graph: GraphState, seen: Long, open: (ActivityItem) -> Unit) {
    if (items.isEmpty()) {
        EmptyState("No activity yet", "New posts, comments and likes on your posts will appear here.")
        return
    }
    val today = LocalDate.now()
    val week = today.with(WeekFields.of(Locale.getDefault()).dayOfWeek(), 1L)
    val sections = items.groupBy {
        val date = Instant.ofEpochMilli(it.latest.receivedAt).atZone(ZoneId.systemDefault()).toLocalDate()
        when {
            date == today -> "Today"
            date == today.minusDays(1) -> "Yesterday"
            date >= week -> "This week"
            else -> "Earlier"
        }
    }
    LazyColumn(contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp)) {
        sections.forEach { (title, rows) ->
            item { Text(title, Modifier.padding(start = 4.dp, top = 14.dp, bottom = 8.dp),
                style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold) }
            itemsIndexed(rows, key = { _, row -> row.latest.id }) { index, row ->
                val top = if (index == 0) 16.dp else 0.dp
                val bottom = if (index == rows.lastIndex) 16.dp else 0.dp
                val event = row.latest
                val names = row.actors.take(2).map { graph.profiles[it]?.name ?: "Peer" }
                val authors = when (row.actors.size) {
                    1 -> names.first()
                    2 -> names.joinToString(" and ")
                    3 -> names.joinToString() + " and 1 other"
                    else -> names.joinToString() + " and ${row.actors.size - 2} others"
                }
                Column(Modifier.clip(RoundedCornerShape(top, top, bottom, bottom))
                    .background(MaterialTheme.colorScheme.surface).clickable { open(row) }) {
                    Row(Modifier.fillMaxWidth().padding(14.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Avatar(names.first(), graph.profilePhotos[event.actor], 42)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(buildAnnotatedString {
                                val post = event.kind == "post"
                                val count = if (row.count == 1) "1 new post" else "${row.count} new posts"
                                withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) {
                                    append(if (post) count else authors)
                                }
                                append(when (event.kind) {
                                    "post" -> " from $authors"
                                    "like" -> " liked your post"
                                    else -> " commented on your post"
                                })
                            })
                            event.comment?.let { Text("“$it”", maxLines = 2,
                                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                                color = MaterialTheme.colorScheme.onSurfaceVariant) }
                            RelativeTime(event.receivedAt, style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (event.id > seen) Box(Modifier.size(8.dp).background(Accent, CircleShape)
                            .semantics { contentDescription = "New" })
                    }
                    if (index != rows.lastIndex) HorizontalDivider(Modifier.padding(start = 68.dp))
                }
            }
        }
    }
}
