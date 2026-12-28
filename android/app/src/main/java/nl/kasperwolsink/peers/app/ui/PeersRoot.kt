package nl.kasperwolsink.peers.app.ui

import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import nl.kasperwolsink.peers.application.api.*
import java.util.UUID

internal class FeedTabTaps {
    private var lastTap: Long? = null

    fun record(isFeed: Boolean, nowMillis: Long): Boolean {
        val doubleTap = isFeed && lastTap?.let { nowMillis - it <= 350L } == true
        lastTap = if (isFeed && !doubleTap) nowMillis else null
        return doubleTap
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PeersRoot(app: PeersApplication) {
    val profileState by app.profileState.collectAsStateWithLifecycle()
    val content by app.contentState.collectAsStateWithLifecycle()
    val rawGraph by app.graphState.collectAsStateWithLifecycle()
    val currentProfileId = (profileState as? ProfileState.Ready)?.profile?.id
    val graph = rawGraph.copy(profilePhotos = rawGraph.profilePhotos.filterKeys {
        it == currentProfileId || it in rawGraph.distances
    })
    val peers by app.peerState.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val perform: (() -> Unit, () -> Unit) -> Unit = { action, success ->
        if (!busy) {
            busy = true
            scope.launch {
                try { withContext(Dispatchers.IO) { action() }; success() }
                catch (exception: Exception) { error = exception.message ?: "Please try again." }
                finally { busy = false }
            }
        }
    }
    var tab by rememberSaveable { mutableIntStateOf(0) }
    val activity by app.activity.collectAsStateWithLifecycle()
    var visitSeen by rememberSaveable { mutableLongStateOf(0L) }
    var profileId by rememberSaveable { mutableStateOf<String?>(null) }
    var connectionsId by rememberSaveable { mutableStateOf<String?>(null) }
    var postId by rememberSaveable { mutableStateOf<String?>(null) }
    var commentsId by rememberSaveable { mutableStateOf<String?>(null) }
    val feedTaps = remember { FeedTabTaps() }
    val feedState = androidx.compose.foundation.lazy.rememberLazyListState()
    LaunchedEffect(postId, commentsId) {
        val detail = (postId ?: commentsId)?.let(UUID::fromString)
        withContext(Dispatchers.IO) { runCatching { app.showDetail(detail) } }
    }
    var form by rememberSaveable { mutableStateOf<String?>(null) }
    var deletePostId by rememberSaveable { mutableStateOf<String?>(null) }
    val current = (profileState as? ProfileState.Ready)?.profile
    var history by rememberSaveable { mutableStateOf("") }
    val rememberRoute: () -> Unit = {
        history += listOf(profileId.orEmpty(), connectionsId.orEmpty(), postId.orEmpty(), commentsId.orEmpty()).joinToString("/") + "|"
    }
    val openProfile: (String) -> Unit = { rememberRoute(); profileId = it; connectionsId = null; postId = null; commentsId = null }
    val openComments: (UUID) -> Unit = { rememberRoute(); commentsId = it.toString() }
    val openPost: (UUID) -> Unit = { rememberRoute(); postId = it.toString() }
    val back: () -> Unit = {
        when {
            form != null -> if (!busy) { form = null }
            history.isNotEmpty() -> {
                val routes = history.dropLast(1).split('|')
                val previous = routes.last().split('/')
                profileId = previous[0].ifEmpty { null }
                connectionsId = previous[1].ifEmpty { null }
                postId = previous[2].ifEmpty { null }
                commentsId = previous[3].ifEmpty { null }
                history = if (routes.size > 1) routes.dropLast(1).joinToString("|") + "|" else ""
            }
            commentsId != null -> commentsId = null
            postId != null -> postId = null
            connectionsId != null -> connectionsId = null
            else -> profileId = null
        }
    }
    BackHandler(form != null || profileId != null || connectionsId != null || postId != null || commentsId != null, back)
    when (val state = profileState) {
        ProfileState.Loading -> StatusScreen("Finding your peers…")
        is ProfileState.Failed -> StatusScreen("Something went wrong", state.error, "Try Again") { perform({ app.retryStartup() }, {}) }
        is ProfileState.NeedsProfile -> ProfileForm(null, null, busy, state.error, onCancel = null) { username, name, bio, visibility, image ->
            perform({ app.createProfile(username, name, bio, visibility, image) }, {})
        }
        is ProfileState.Ready -> {
            LaunchedEffect(tab, activity.latest, history) {
                if (tab == 2 && history.isEmpty()) {
                    try { withContext(Dispatchers.IO) { app.markActivitySeen(activity.latest) } }
                    catch (e: android.database.SQLException) { error = e.message }
                }
            }
            LaunchedEffect(tab) {
                if (tab == 0) {
                    try { withContext(Dispatchers.IO) { app.closePostBatch() } }
                    catch (e: android.database.SQLException) { error = e.message }
                }
            }
            val shownProfile = graph.profiles[profileId ?: state.profile.id] ?: state.profile
            val title = when {
                commentsId != null -> "Comments"
                postId != null -> "Post"
                connectionsId != null -> "Connections"
                profileId != null -> shownProfile.name
                tab == 0 -> "Peers"
                tab == 1 -> "Nearby"
                tab == 2 -> "Activity"
                else -> "Profile"
            }
            val showingFeed = tab == 0 && profileId == null && connectionsId == null &&
                postId == null && commentsId == null
            // A new feed generation also resets the list to the top.
            val feedBar = key(content.feedGeneration) {
                TopAppBarDefaults.exitUntilCollapsedScrollBehavior()
            }
            Scaffold(
                modifier = if (showingFeed) Modifier.nestedScroll(feedBar.nestedScrollConnection) else Modifier,
                containerColor = Color.Transparent, topBar = {
                LargeTopAppBar(title = { Text(title, fontWeight = FontWeight.Bold) }, navigationIcon = {
                    if (profileId != null || connectionsId != null || postId != null || commentsId != null) IconButton(onClick = back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                    else if (tab == 3) {
                        var visibilityMenu by remember { mutableStateOf(false) }
                        Box {
                            IconButton(onClick = { visibilityMenu = true }) { Icon(Icons.Default.Groups, "Post visibility", tint = Accent) }
                            DropdownMenu(visibilityMenu, { visibilityMenu = false }) {
                                nl.kasperwolsink.peers.application.domain.PostVisibility.entries.forEach { visibility ->
                                    DropdownMenuItem(text = { Text((if (visibility == state.profile.postVisibility) "✓  " else "") + visibility.title()) }, enabled = !busy, onClick = { visibilityMenu = false; perform({ app.updatePostVisibility(visibility) }, {}) })
                                }
                            }
                        }
                    }
                }, actions = {
                    if (profileId == null && postId == null && (tab == 0 || tab == 3) && commentsId == null && connectionsId == null) IconButton(onClick = { form = "post" }) { Icon(Icons.Default.Add, "Create post", tint = Color.White, modifier = Modifier.size(34.dp).background(Accent, CircleShape).padding(5.dp)) }
                    if (tab == 3 && profileId == null && postId == null && commentsId == null && connectionsId == null) IconButton(onClick = { form = "edit" }) { Icon(Icons.Default.Edit, "Edit profile", tint = Accent) }
                }, colors = TopAppBarDefaults.largeTopAppBarColors(
                    containerColor = Color.Transparent,
                    scrolledContainerColor = Color.Transparent,
                ), scrollBehavior = if (showingFeed) feedBar else null)
            }, bottomBar = {
                NavigationBar(containerColor = Color.Transparent, tonalElevation = 0.dp) {
                    val labels = listOf("Feed", "Nearby", "Activity", "Profile")
                    val icons = listOf(Icons.Default.Home, Icons.Default.WifiTethering, Icons.Default.Notifications, Icons.Default.AccountCircle)
                    labels.forEachIndexed { index, label ->
                        NavigationBarItem(colors = NavigationBarItemDefaults.colors(selectedIconColor = Accent, selectedTextColor = Accent, indicatorColor = Color.Transparent, unselectedIconColor = MaterialTheme.colorScheme.onSurfaceVariant, unselectedTextColor = MaterialTheme.colorScheme.onSurfaceVariant), selected = tab == index, onClick = {
                            if (index == 2 && tab != 2) visitSeen = activity.seen
                            if (feedTaps.record(index == 0, SystemClock.uptimeMillis())) {
                                scope.launch {
                                    feedState.animateScrollToItem(0)
                                    feedBar.state.heightOffset = 0f
                                    feedBar.state.contentOffset = 0f
                                }
                            }
                            tab = index
                            history = ""
                            profileId = null
                            connectionsId = null
                            postId = null
                            commentsId = null
                        }, icon = {
                            BadgedBox(badge = {
                                if (index == 2 && activity.unseen) Badge(containerColor = Accent)
                            }) { Icon(icons[index], if (index == 2 && activity.unseen) "Activity, new items" else label, Modifier.size(28.dp)) }
                        }, label = { Text(label) })
                    }
                }
            }) { padding ->
                Box(Modifier.padding(padding).fillMaxSize()) {
                    when {
                        commentsId != null -> CommentsScreen(UUID.fromString(commentsId), content, graph, state.profile.id, busy, openProfile,
                            onLike = { id -> val post = UUID.fromString(commentsId); perform({ app.toggleLike(post, id) }, {}) },
                            onSend = { body, success -> val id = UUID.fromString(commentsId); perform({ app.addComment(id, body) }, success) },
                            onDelete = { id -> perform({ app.deleteComment(id) }, {}) })
                        postId != null -> {
                            val post = content.detail?.takeIf { it.id.toString() == postId }
                            if (post == null) EmptyState("Post unavailable", "This post is no longer available.")
                            else FeedScreen(app, listOf(post), content, graph, state.profile.id, busy, openProfile, openComments,
                                { id -> perform({ app.toggleLike(id) }, {}) }, { deletePostId = it.toString() }, {}, showHeading = false)
                        }
                        connectionsId != null -> ConnectionsScreen(connectionsId!!, graph, openProfile)
                        profileId != null || tab == 3 -> ProfileScreen(app, shownProfile, state.profile, content, graph, busy, openPost,
                            { rememberRoute(); connectionsId = shownProfile.id }, { form = "post" })
                        tab == 2 -> ActivityScreen(activity.items, graph, visitSeen) { item ->
                            when (item.latest.kind) {
                                "post" -> perform({ app.showNewPosts() }, {
                                    feedState.requestScrollToItem(0)
                                    tab = 0
                                })
                                "comment" -> openComments(item.latest.postId)
                                else -> openPost(item.latest.postId)
                            }
                        }
                        tab == 1 -> NearbyScreen(peers, graph, busy, openProfile, app::refreshNearby, app::setNearbyVisible) { endpoint -> perform({ app.requestNearbyConnection(endpoint) }, {}) }
                        else -> {
                            FeedScreen(app, content.posts, content, graph, state.profile.id, busy, openProfile, openComments,
                                { id -> perform({ app.toggleLike(id) }, {}) }, { deletePostId = it.toString() },
                                { form = "post" }, state = feedState,
                                onSort = { order -> perform({ app.sortFeed(order) }, {}) })
                            if (content.hasNewPosts) {
                                ElevatedButton(
                                    onClick = { perform({ app.showNewPosts() }, {}) },
                                    enabled = !busy,
                                    modifier = Modifier.align(Alignment.TopCenter).padding(top = 8.dp),
                                ) {
                                    Text("New posts ↑")
                                }
                            }
                        }
                    }
                    if (content.feedFailure != null || commentsId != null || postId != null ||
                        (tab == 0 && profileId == null && connectionsId == null)) {
                        (content.feedFailure?.message ?: content.error)?.let { message ->
                            Snackbar(
                                modifier = Modifier.align(Alignment.BottomCenter).padding(12.dp),
                                dismissAction = {
                                    if (content.feedFailure != null) {
                                        IconButton(onClick = { app.dismissFeedFailure() }) {
                                            Icon(Icons.Default.Close, contentDescription = "Dismiss")
                                        }
                                    }
                                },
                                action = {
                                    TextButton(enabled = !busy, onClick = { perform({ app.retryFeed() }, {}) }) {
                                        Text("Try Again", color = MaterialTheme.colorScheme.inversePrimary)
                                    }
                                },
                            ) { Text(message) }
                        }
                    }
                    if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                }
            }
        }
    }
    if (current != null && form != null) {
        if (form == "post") {
            PostForm(busy, { if (!busy) form = null }) { description, images ->
                perform({ app.createPost(description, images) }, { form = null })
            }
        } else ModalBottomSheet(onDismissRequest = { if (!busy) form = null }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = MaterialTheme.colorScheme.background, dragHandle = null) {
            ProfileForm(current, graph.profilePhotos[current.id], busy, null, { if (!busy) form = null }) { _, _, bio, _, image ->
                perform({ app.updateProfile(bio, image) }, { form = null })
            }
        }
    }
    peers.incomingRequest?.let { request ->
        AlertDialog(onDismissRequest = { perform({ app.respondToNearbyRequest(false) }, {}) }, title = { Text("Connection request") },
            text = { Text("@${request.username} would like to connect with you.") },
            confirmButton = { TextButton(enabled = !busy, onClick = { perform({ app.respondToNearbyRequest(true) }, {}) }) { Text("Accept") } },
            dismissButton = { TextButton(enabled = !busy, onClick = { perform({ app.respondToNearbyRequest(false) }, {}) }) { Text("Decline") } })
    }
    deletePostId?.let { id ->
        AlertDialog(onDismissRequest = { deletePostId = null }, title = { Text("Delete post?") }, text = { Text("This also removes its comments and likes.") },
            confirmButton = { TextButton(enabled = !busy, onClick = { perform({ app.deletePost(UUID.fromString(id)) }, { deletePostId = null; if (postId == id) postId = null }) }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { deletePostId = null }) { Text("Cancel") } })
    }
    error?.let { message -> AlertDialog(onDismissRequest = { error = null }, title = { Text("Something went wrong") }, text = { Text(message) }, confirmButton = { TextButton(onClick = { error = null }) { Text("OK") } }) }
}
