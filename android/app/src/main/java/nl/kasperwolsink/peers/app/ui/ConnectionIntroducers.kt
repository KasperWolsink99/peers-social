package nl.kasperwolsink.peers.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import nl.kasperwolsink.peers.application.api.GraphState

@Composable
internal fun ConnectionIntroducers(graph: GraphState, profileId: String, modifier: Modifier = Modifier) {
    val introducers = graph.introducersFor(profileId)
    if (introducers.isEmpty()) return

    val visible = introducers.take(2)
    val remaining = introducers.size - visible.size
    val names = visible.joinToString(if (remaining > 0) ", " else " and ") {
        it.name.trim().substringBefore(' ')
    }
    val suffix = if (remaining > 0) " +$remaining" else ""
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(horizontalArrangement = Arrangement.spacedBy((-6).dp)) {
            visible.forEach { Avatar(it.name, graph.profilePhotos[it.id], 22) }
        }
        Text(
            "Connected through $names$suffix",
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
