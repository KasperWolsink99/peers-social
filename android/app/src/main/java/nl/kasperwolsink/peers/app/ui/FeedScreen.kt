package nl.kasperwolsink.peers.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Sync
import androidx.compose.ui.draw.clip
import kotlinx.coroutines.launch
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import nl.kasperwolsink.peers.application.domain.PostImage
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.ChatBubbleOutline
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import nl.kasperwolsink.peers.application.api.*
import nl.kasperwolsink.peers.application.domain.ImagePolicy
import nl.kasperwolsink.peers.application.domain.Post
import nl.kasperwolsink.peers.application.domain.TextLimit
import java.util.UUID

@Composable
fun FeedScreen(app: PeersApplication, posts: List<Post>, content: ContentState, graph: GraphState, currentId: String, busy: Boolean,
               onProfile: (String) -> Unit, onComments: (UUID) -> Unit, onLike: (UUID) -> Unit, onDelete: (UUID) -> Unit,
               onCreate: () -> Unit, showHeading: Boolean = true,
               state: LazyListState = rememberLazyListState(), onSort: (FeedSort) -> Unit = {}) {
    val timeline = if (showHeading) content.timeline else posts
    val scope = rememberCoroutineScope()
    fun resize(group: FeedGroup, limit: Int) {
        scope.launch {
            if (limit == 3) {
                val index = timeline.indexOfFirst { it.id == group.rows.first().post.id }
                if (index >= 0) state.scrollToItem(index + 1)
            }
            withContext(Dispatchers.IO) { runCatching { app.expandBatch(group.batch.id, limit) } }
        }
    }
    if (showHeading) {
        var generation by remember(state) { mutableLongStateOf(content.feedGeneration) }
        LaunchedEffect(state) {
            snapshotFlow { state.canScrollBackward }.collect { reading ->
                withContext(Dispatchers.IO) { runCatching { app.trackReading(reading) } }
            }
        }
        LaunchedEffect(state, timeline.size, posts.lastOrNull()?.id, content.feedGeneration, content.revision) {
            if (generation != content.feedGeneration) {
                state.scrollToItem(0)
                generation = content.feedGeneration
            }
            snapshotFlow {
                val last = state.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
                posts.size >= 10 && last >= timeline.size - 1
            }.collect { nearEnd ->
                if (nearEnd) withContext(Dispatchers.IO) {
                    runCatching { app.more(posts.lastOrNull()?.id, content.feedGeneration, grouped = true) }
                }
            }
        }
    }
    LazyColumn(Modifier.fillMaxSize(), state = state, contentPadding = PaddingValues(horizontal = 16.dp, vertical = 18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (showHeading && posts.isNotEmpty()) item {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("YOUR CIRCLE", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                    var expanded by remember { mutableStateOf(false) }
                    Box {
                        TextButton(onClick = { expanded = true }) {
                            Text(content.sort.title + " ▾", style = MaterialTheme.typography.titleMedium)
                        }
                        DropdownMenu(expanded, { expanded = false }) {
                            FeedSort.entries.forEach { sort ->
                                DropdownMenuItem(text = { Text(sort.title) }, enabled = !busy, onClick = {
                                    expanded = false
                                    if (sort != content.sort) onSort(sort)
                                })
                            }
                        }
                    }
                }
            }
        }
        if (posts.isEmpty()) item { EmptyState("Start the conversation", "Share a moment and give your nearby peers something to talk about.", "Share your first post", onCreate) }
        items(timeline, key = { it.id.toString() }) { post ->
            val group = if (showHeading) content.groups[post.id] else null
            if (group == null && showHeading) Spacer(Modifier.height(10.dp))
            if (group != null && group.rows.first().post.id == post.id) {
                Row(Modifier.fillMaxWidth().padding(top = 10.dp).heightIn(min = 48.dp)
                    .then(if (group.expanded) Modifier.clickable { resize(group, 3) } else Modifier),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Default.Sync, null, tint = Accent, modifier = Modifier.size(18.dp))
                    RelativeTime(group.batch.started, "Synced ", Modifier.weight(1f), MaterialTheme.typography.labelLarge)
                    Text("${group.count} posts", style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (group.expanded) Icon(Icons.Default.ExpandLess, "Show less", tint = Accent)
                }
            }
            val author = graph.profiles[post.posterId]
            Card(modifier = Modifier.animateItem(), shape = RoundedCornerShape(24.dp), border = BorderStroke(1.dp, MaterialTheme.colorScheme.onSurface.copy(alpha = .07f)), elevation = CardDefaults.cardElevation(defaultElevation = 2.dp), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)) {
                Row(Modifier.fillMaxWidth().clickable { onProfile(post.posterId) }.padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Avatar(author?.name ?: "Peer", graph.profilePhotos[post.posterId], 44)
                    Column(Modifier.weight(1f)) {
                        Text(author?.name ?: "Peer", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Bold)
                    }
                    if (post.posterId == currentId) {
                        var menu by remember { mutableStateOf(false) }
                        Box {
                            IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreHoriz, "Post options", tint = Accent) }
                            DropdownMenu(menu, { menu = false }) {
                                DropdownMenuItem(text = { Text("Delete", color = MaterialTheme.colorScheme.error) }, enabled = !busy, onClick = { menu = false; onDelete(post.id) })
                            }
                        }
                    }
                }
                PostGallery(post, app, content.mediaRevision)
                Column(modifier = Modifier.align(Alignment.End).padding(top = 10.dp, end = 16.dp), horizontalAlignment = Alignment.End) {
                    RelativeTime(post.createdAt, prefix = "Created ", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (post.posterId != currentId && group == null) {
                        RelativeTime(content.receivedAt[post.id] ?: post.createdAt, prefix = "Synced ", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                ConnectionIntroducers(graph, post.posterId, Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
                if (post.description.isNotEmpty()) Text(post.description, Modifier.padding(start = 16.dp, end = 16.dp, top = 16.dp))
                Row(Modifier.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    TextButton(enabled = !busy, onClick = { onLike(post.id) }, colors = ButtonDefaults.textButtonColors(contentColor = if (post.id in content.likedPostIds) Color.Red else MaterialTheme.colorScheme.onSurface)) {
                        Icon(if (post.id in content.likedPostIds) Icons.Default.Favorite else Icons.Default.FavoriteBorder, if (post.id in content.likedPostIds) "Unlike post" else "Like post")
                        Spacer(Modifier.width(8.dp)); Text("${content.likeCounts[post.id] ?: 0}")
                    }
                    TextButton(onClick = { onComments(post.id) }, colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSurface)) {
                        Icon(Icons.Default.ChatBubbleOutline, "Comments"); Spacer(Modifier.width(8.dp)); Text("${content.commentsByPost[post.id]?.size ?: 0}")
                    }
                }
                content.commentsByPost[post.id]?.maxByOrNull { it.createdAt }?.let { comment ->
                    Row(Modifier.fillMaxWidth().clickable { onComments(post.id) }.padding(start = 16.dp, end = 16.dp, bottom = 16.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(graph.profiles[comment.authorId]?.name ?: "Peer", fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.labelSmall)
                        Text(comment.body, maxLines = 2, style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
            if (group != null && group.count > 3 && group.rows.last().post.id == post.id) {
                if (group.expanded && group.rows.size < group.count) {
                    LaunchedEffect(group.batch.id, group.rows.size) { resize(group, group.rows.size + 10) }
                } else {
                    TextButton(onClick = { resize(group, if (group.expanded) 3 else 13) },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                        if (!group.expanded) {
                            Row(horizontalArrangement = Arrangement.spacedBy((-8).dp)) {
                                group.thumbnails.forEach { picture ->
                                    PostPhoto(app, content.mediaRevision, picture, "",
                                        Modifier.size(32.dp).clip(CircleShape))
                                }
                            }
                            Spacer(Modifier.width(10.dp))
                        }
                        val n = group.count - 3
                        Text(if (group.expanded) "Show less" else if (n == 1) "+ 1 other post" else "+ $n other posts")
                        Icon(if (group.expanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore, null)
                    }
                }
            }
        }
    }
}

@Composable
fun PostPhoto(app: PeersApplication, revision: Long, image: PostImage, description: String, modifier: Modifier) {
    var data by remember(image) { mutableStateOf<ByteArray?>(null) }
    LaunchedEffect(image, revision) {
        if (data == null) data = withContext(Dispatchers.IO) { runCatching { app.image(image) }.getOrNull() }
    }
    Photo(data, description, modifier)
}

@Composable
private fun PostGallery(post: Post, app: PeersApplication, revision: Long) {
    if (post.images.size == 1) {
        PostPhoto(app, revision, post.images[0], "Post picture", Modifier.fillMaxWidth().aspectRatio(ImagePolicy.Frame.POST.aspectRatio))
    } else {
        val pager = rememberPagerState(pageCount = { post.images.size })
        Box(Modifier.fillMaxWidth()) {
            HorizontalPager(state = pager) { index ->
                PostPhoto(app, revision, post.images[index], "Picture ${index + 1} of ${post.images.size}",
                    Modifier.fillMaxWidth().aspectRatio(ImagePolicy.Frame.POST.aspectRatio))
            }
            Text("${pager.currentPage + 1} / ${post.images.size}",
                Modifier.align(Alignment.BottomEnd).padding(12.dp)
                    .background(Color.Black.copy(alpha = .6f), CircleShape)
                    .padding(horizontal = 10.dp, vertical = 6.dp),
                color = Color.White, style = MaterialTheme.typography.labelMedium)
        }
    }
}

@Composable
fun CommentsScreen(postId: UUID, content: ContentState, graph: GraphState, currentId: String, busy: Boolean,
                   onProfile: (String) -> Unit, onSend: (String, () -> Unit) -> Unit, onLike: (UUID) -> Unit, onDelete: (UUID) -> Unit) {
    var body by rememberSaveable(postId.toString()) { mutableStateOf("") }
    val comments = content.commentsByPost[postId].orEmpty().sortedBy { it.createdAt }
    if (content.detail?.id != postId && content.posts.none { it.id == postId }) { EmptyState("Post unavailable", "This post is no longer available."); return }
    Column(Modifier.fillMaxSize().imePadding()) {
        LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            if (comments.isEmpty()) item { EmptyState("No comments yet", "Be the first to start a conversation.") }
            items(comments, key = { it.id.toString() }) { comment ->
                val author = graph.profiles[comment.authorId]
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(Modifier.clickable { onProfile(comment.authorId) }) { Avatar(author?.name ?: "Peer", graph.profilePhotos[comment.authorId], 38) }
                    Column(Modifier.weight(1f)) {
                        Text(author?.name ?: "Peer", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Bold)
                        Text(comment.body)
                        val likers = content.commentLikers[comment.id].orEmpty()
                        val liked = currentId in likers
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            RelativeTime(comment.createdAt, style = MaterialTheme.typography.labelSmall)
                            TextButton(enabled = !busy, onClick = { onLike(comment.id) },
                                colors = ButtonDefaults.textButtonColors(contentColor = if (liked) Color.Red else MaterialTheme.colorScheme.onSurface)) {
                                Icon(if (liked) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
                                    if (liked) "Unlike comment" else "Like comment")
                                if (likers.isNotEmpty()) Text(" ${likers.size}")
                            }
                        }
                    }
                    if (comment.authorId == currentId) IconButton(enabled = !busy, onClick = { onDelete(comment.id) }) { Icon(Icons.Default.Delete, "Delete comment") }
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val count = TextLimit.COMMENT.count(body)
            OutlinedTextField(body, { body = it }, isError = count > TextLimit.COMMENT.maximum,
                supportingText = { Text("$count / ${TextLimit.COMMENT.maximum}") }, placeholder = { Text("Add a comment…") }, enabled = !busy, modifier = Modifier.weight(1f), maxLines = 4)
            TextButton(enabled = !busy && TextLimit.COMMENT.accepts(body), onClick = { onSend(body) { body = "" } }) { Text("Send") }
        }
    }
}
