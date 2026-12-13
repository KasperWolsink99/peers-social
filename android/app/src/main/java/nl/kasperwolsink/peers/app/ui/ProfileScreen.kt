package nl.kasperwolsink.peers.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import nl.kasperwolsink.peers.application.api.*
import nl.kasperwolsink.peers.application.domain.*
import java.util.UUID

@Composable
fun ProfileScreen(app: PeersApplication, profile: Profile, current: Profile, content: ContentState, graph: GraphState, busy: Boolean, onPost: (UUID) -> Unit,
                  onConnections: () -> Unit, onCreate: () -> Unit) {
    var posts by remember(profile.id) { mutableStateOf(emptyList<Post>()) }
    DisposableEffect(profile.id) {
        onDispose { app.closeGrid(profile.id) }
    }
    LaunchedEffect(profile.id, content.revision) {
        posts = withContext(Dispatchers.IO) { app.profilePosts(profile.id) }
    }
    val own = profile.id == current.id
    val visible = own || profile.id in graph.distances
    LazyVerticalGrid(GridCells.Fixed(3), Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        item(span = { GridItemSpan(3) }) {
            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                    Avatar(profile.name, graph.profilePhotos[profile.id], 76)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                        Text(profile.name, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                        Text(profile.id.take(8), style = MaterialTheme.typography.labelSmall, fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        val introducers = graph.introducers[profile.id].orEmpty().mapNotNull { graph.profiles[it]?.name }
                        if (introducers.isNotEmpty()) Text("Connected through ${introducers.take(2).joinToString(" and ")}", style = MaterialTheme.typography.labelSmall)
                        if (profile.bio.isNotBlank()) Text(profile.bio, Modifier.padding(top = 3.dp))
                        Row(Modifier.padding(top = 5.dp), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                            Column { Text("${posts.size}", fontWeight = FontWeight.Bold); Text("Posts", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                            Column(Modifier.clickable(onClick = onConnections)) { Text("${profile.connectionCount}", fontWeight = FontWeight.Bold); Text("Connections", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                        }
                    }
                }
                HorizontalDivider(Modifier.padding(top = 8.dp, bottom = 2.dp), color = MaterialTheme.colorScheme.onSurface.copy(alpha = .15f))
            }
        }
        if (!visible) item(span = { GridItemSpan(3) }) { EmptyState("Posts unavailable", "${profile.name} is outside your network. Their posts are not shared with you.") }
        else if (posts.isEmpty()) item(span = { GridItemSpan(3) }) {
            EmptyState("No Posts Yet", if (own) "Share your first moment to start your profile grid." else "${profile.name} has no posts visible to you.", if (own) "Create your first post" else null, onCreate)
        }
        else items(posts, key = { it.id.toString() }) { post ->
            PostPhoto(app, content.mediaRevision, post.images.first(), post.description.ifEmpty { "Open post" }, Modifier.fillMaxWidth().aspectRatio(ImagePolicy.Frame.POST.aspectRatio).clickable { onPost(post.id) })
        }
    }
}

@Composable
fun ConnectionsScreen(profileId: String, graph: GraphState, onProfile: (String) -> Unit) {
    val profiles = graph.connectionsByProfile[profileId].orEmpty().mapNotNull { graph.profiles[it] }.sortedBy { it.name.lowercase() }
    LazyColumn(contentPadding = PaddingValues(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (profiles.isEmpty()) item { EmptyState("No connections yet", "Connect with people nearby to grow your circle.") }
        items(profiles, key = { it.id }) { profile ->
            Card(Modifier.fillMaxWidth().clickable { onProfile(profile.id) }) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Avatar(profile.name, graph.profilePhotos[profile.id])
                    Text(profile.name, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}
