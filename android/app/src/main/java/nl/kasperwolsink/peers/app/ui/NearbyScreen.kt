package nl.kasperwolsink.peers.app.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.WifiTethering
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import nl.kasperwolsink.peers.application.api.GraphState
import nl.kasperwolsink.peers.application.sync.*

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NearbyScreen(state: PeerState, graph: GraphState, busy: Boolean, onProfile: (String) -> Unit,
                 onRefresh: () -> Unit, onVisible: (Boolean) -> Unit, onConnect: (String) -> Unit) {
    DisposableEffect(Unit) {
        onVisible(true)
        onDispose { onVisible(false) }
    }
    var diagnostics by remember { mutableStateOf(false) }
    if (diagnostics) {
        val clipboard = LocalClipboardManager.current
        val report = (RadioService.entries.map { "${it.name.lowercase()}: ${state.radio[it] ?: "Off"}" } +
            state.events).joinToString("\n")
        AlertDialog(onDismissRequest = { diagnostics = false }, title = { Text("Nearby diagnostics") },
            text = { LazyColumn { item { Text(report, style = MaterialTheme.typography.bodySmall) } } },
            confirmButton = { TextButton(onClick = { clipboard.setText(AnnotatedString(report)) }) { Text("Copy logs") } },
            dismissButton = { TextButton(onClick = { diagnostics = false }) { Text("Done") } })
    }
    val recent = state.recent.values.filter { it.profileId !in graph.connectedProfileIds }
    val connected = state.peers.filter { it.profileId in graph.connectedProfileIds }
    val new = state.peers.filter { it.profileId !in graph.connectedProfileIds }
    val offline = graph.connectedProfileIds.filter { id -> connected.none { it.profileId == id } }.mapNotNull { graph.profiles[it] }.sortedBy { it.name.lowercase() }
    PullToRefreshBox(isRefreshing = state.radio[RadioService.DISCOVERY] == "Starting", onRefresh = onRefresh) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item { TextButton(onClick = { diagnostics = true }) { Text("Nearby diagnostics") } }
            state.radio.forEach { (service, status) ->
                if (status.startsWith("Retrying")) item { Text("${service.name.lowercase()} · $status") }
            }
            if (connected.isNotEmpty() || offline.isNotEmpty()) item { Text("ALREADY CONNECTED", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 20.dp, top = 12.dp)) }
            items(connected, key = { it.endpointId }) { peer -> PeerRow(peer, state, graph, busy, true, onProfile, onConnect) }
            items(offline, key = { it.id }) { profile ->
                Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface), shape = RoundedCornerShape(12.dp), modifier = Modifier.fillMaxWidth().clickable { onProfile(profile.id) }) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Avatar(profile.name, graph.profilePhotos[profile.id], 38)
                        Column(Modifier.weight(1f)) {
                            Text(profile.name, fontWeight = FontWeight.Bold)
                            Text("@${profile.username}")
                            SyncDate(state.lastSyncDates[profile.id])
                        }
                        Text(if (profile.id in state.recent) "Recently seen" else "Not nearby", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
            item { Text("NOT CONNECTED", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 20.dp, top = 12.dp)) }
            items(recent) { peer -> Text("@${peer.username} · Recently seen") }
            if (new.isEmpty() && recent.isEmpty()) item { Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface), shape = RoundedCornerShape(12.dp)) { Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(vertical = 24.dp)) { Icon(Icons.Default.WifiTethering, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(28.dp)); EmptyState(if (state.transportError != null) "Nearby issue" else if (connected.isNotEmpty()) "No new nearby users" else "No nearby users", state.transportError ?: "Keep this screen open while looking for people nearby.") } } }
            else {
                state.transportError?.let { message -> item { Text(message, color = MaterialTheme.colorScheme.error) } }
                items(new, key = { it.endpointId }) { peer -> PeerRow(peer, state, graph, busy, false, onProfile, onConnect) }
            }
        }
    }
}

@Composable
private fun SyncDate(time: Long?) {
    val style = MaterialTheme.typography.labelSmall
    val color = MaterialTheme.colorScheme.onSurfaceVariant
    if (time == null) Text("Not synced yet", style = style, color = color)
    else Text("Last synced ${rememberRelativeTime(time)}", style = style, color = color)
}

@Composable
private fun PeerRow(peer: NearbyPeer, state: PeerState, graph: GraphState, busy: Boolean, connected: Boolean, onProfile: (String) -> Unit, onConnect: (String) -> Unit) {
    val profile = graph.profiles[peer.profileId]
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface), shape = RoundedCornerShape(12.dp), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Avatar(profile?.name ?: peer.username, graph.profilePhotos[peer.profileId], 38)
            Column(Modifier.weight(1f).then(if (profile != null) Modifier.clickable { onProfile(peer.profileId) } else Modifier)) {
                Text(profile?.name ?: "@${peer.username}", fontWeight = FontWeight.Bold)
                if (profile != null) Text("@${profile.username}")
                if (connected) SyncDate(state.lastSyncDates[peer.profileId])
                peer.error?.let { Text(it, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error) }
            }
            when (peer.status) {
                PeerStatus.REQUESTING -> Text("Requesting…", style = MaterialTheme.typography.labelSmall)
                PeerStatus.AUTHENTICATING, PeerStatus.SYNCING -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    CircularProgressIndicator(Modifier.size(24.dp))
                    Text(if (peer.status == PeerStatus.SYNCING) "Syncing" else "Connecting", style = MaterialTheme.typography.labelSmall)
                }
                else -> Button(enabled = !busy, onClick = { onConnect(peer.endpointId) }) { Text(if (connected) "Sync now" else "Connect") }
            }
        }
    }
}
