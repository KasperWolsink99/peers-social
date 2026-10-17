package nl.kasperwolsink.peers.app.ui

import android.content.Context
import android.net.Uri
import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.background
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import nl.kasperwolsink.peers.application.domain.*

private fun readPhoto(context: Context, uri: Uri): ByteArray {
    val bytes = context.contentResolver.openInputStream(uri)?.use { stream ->
        // Bound allocations before decoding a user-selected file.
        val output = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        while (true) {
            val count = stream.read(buffer)
            if (count < 0) break
            require(output.size() + count <= 10 * 1024 * 1024) { "Choose a photo smaller than 10 MB." }
            output.write(buffer, 0, count)
        }
        output.toByteArray()
    } ?: throw IllegalArgumentException("The selected photo could not be opened.")
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    require(bounds.outWidth > 0 && bounds.outHeight > 0) { "The selected photo could not be loaded." }
    return bytes
}

@Composable
private fun PhotoPicker(enabled: Boolean, label: String = "Change photo", large: Boolean = false, onPhoto: (ByteArray) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) {
            loading = true
            scope.launch {
                try {
                    val data = withContext(Dispatchers.IO) {
                        readPhoto(context, uri)
                    }
                    onPhoto(data); error = null
                } catch (exception: Exception) { error = exception.message ?: "The selected photo could not be loaded." }
                finally { loading = false }
            }
        }
    }
    val launch = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
    if (large) {
        OutlinedButton(onClick = launch, enabled = enabled && !loading, modifier = Modifier.fillMaxWidth().height(220.dp), shape = RoundedCornerShape(24.dp), border = BorderStroke(1.dp, Accent.copy(alpha = .25f)), colors = ButtonDefaults.outlinedButtonColors(containerColor = Accent.copy(alpha = .07f))) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Icon(Icons.Default.AddPhotoAlternate, null, Modifier.size(48.dp))
                Text(if (loading) "Loading photo…" else "Choose a photo", style = MaterialTheme.typography.titleLarge)
                Text("Tap to browse your photo library", color = Accent.copy(alpha = .6f))
            }
        }
    } else TextButton(enabled = enabled && !loading, onClick = launch) { Text(if (loading) "Loading photo…" else label, fontWeight = FontWeight.SemiBold) }
    error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
}

fun PostVisibility.title(): String = when (this) {
    PostVisibility.FRIENDS -> "Friends"
    PostVisibility.FRIENDS_OF_FRIENDS -> "Friends of friends"
    PostVisibility.EXTENDED_NETWORK -> "Extended network"
}

@Composable
fun VisibilityPicker(value: PostVisibility, enabled: Boolean = true, onChange: (PostVisibility) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Column {
        Text("Who can see your posts", style = MaterialTheme.typography.labelLarge)
        Box {
            OutlinedButton(enabled = enabled, onClick = { expanded = true }) { Text(value.title()) }
            DropdownMenu(expanded, { expanded = false }) {
                PostVisibility.entries.forEach { option -> DropdownMenuItem(text = { Text(option.title()) }, onClick = { expanded = false; onChange(option) }) }
            }
        }
    }
}

@Composable
private fun FormField(title: String, value: String, onChange: (String) -> Unit, placeholder: String, icon: ImageVector, enabled: Boolean, lines: Int = 1) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title.uppercase(), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, fontWeight = FontWeight.Bold)
        TextField(value, onChange, placeholder = { Text(placeholder) }, leadingIcon = { Icon(icon, null, tint = Accent) }, enabled = enabled, minLines = lines, singleLine = lines == 1,
            modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(18.dp), colors = TextFieldDefaults.colors(
                focusedContainerColor = MaterialTheme.colorScheme.surface, unfocusedContainerColor = MaterialTheme.colorScheme.surface,
                disabledContainerColor = MaterialTheme.colorScheme.surface, focusedIndicatorColor = Color.Transparent,
                unfocusedIndicatorColor = Color.Transparent, disabledIndicatorColor = Color.Transparent))
    }
}

@Composable
private fun SheetToolbar(title: String, action: String, enabled: Boolean, onCancel: () -> Unit, onSave: () -> Unit) {
    Box(Modifier.fillMaxWidth().height(56.dp)) {
        TextButton(onClick = onCancel, modifier = Modifier.align(Alignment.CenterStart)) { Text("Cancel") }
        Text(title, modifier = Modifier.align(Alignment.Center), fontWeight = FontWeight.SemiBold)
        TextButton(onClick = onSave, enabled = enabled, modifier = Modifier.align(Alignment.CenterEnd)) { Text(action, fontWeight = FontWeight.Bold) }
    }
}

@Composable
fun ProfileForm(profile: Profile?, photo: ByteArray?, busy: Boolean, error: String?, onCancel: (() -> Unit)?,
                onSave: (String, String, String, PostVisibility, ByteArray?) -> Unit) {
    var username by rememberSaveable(profile?.id) { mutableStateOf(profile?.username ?: "") }
    var name by rememberSaveable(profile?.id) { mutableStateOf(profile?.name ?: "") }
    var bio by rememberSaveable(profile?.id) { mutableStateOf(profile?.bio ?: "") }
    var visibility by rememberSaveable(profile?.id) { mutableStateOf(profile?.postVisibility ?: PostVisibility.FRIENDS) }
    var image by remember { mutableStateOf<ByteArray?>(null) }
    Column(Modifier.fillMaxWidth().safeDrawingPadding().imePadding().verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        if (profile == null) {
            Icon(Icons.Default.People, null, tint = Accent, modifier = Modifier.size(58.dp).background(Accent.copy(alpha = .12f), RoundedCornerShape(18.dp)).padding(14.dp))
            Text("Welcome to Peers", style = MaterialTheme.typography.headlineLarge)
        } else SheetToolbar("Edit Profile", "Save", !busy, { onCancel?.invoke() }, { onSave(username, name, bio, visibility, image) })
        if (profile == null) Text("Create a profile so the people around you know who they're sharing with.")
        Column(Modifier.fillMaxWidth().background(if (profile != null) MaterialTheme.colorScheme.surface else Color.Transparent, RoundedCornerShape(12.dp)).padding(20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Avatar(name.ifEmpty { "You" }, image ?: photo, if (profile == null) 96 else 104)
            PhotoPicker(!busy, if (profile == null) "Add profile photo" else "Change photo") { image = it }
        }
        if (profile == null) {
            FormField("Username", username, { username = it }, "yourhandle", Icons.Default.AlternateEmail, !busy)
            FormField("Name", name, { name = it }, "Your name", Icons.Default.Person, !busy)
        }
        FormField("Bio", bio, { bio = it }, "A little about you", Icons.Default.Subject, !busy, 3)
        if (profile == null) VisibilityPicker(visibility, !busy) { visibility = it }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        if (profile == null) Button(shape = RoundedCornerShape(18.dp), onClick = { onSave(username, name, bio, visibility, image) }, enabled = !busy && username.isNotBlank() && name.isNotBlank(), modifier = Modifier.fillMaxWidth()) { Text(if (busy) "Saving…" else if (profile == null) "Create my profile" else "Save") }

    }
}

@Composable
fun PostForm(busy: Boolean, onCancel: () -> Unit, onSave: (String, List<ByteArray>) -> Unit) {
    var description by rememberSaveable { mutableStateOf("") }
    var images by remember { mutableStateOf<List<ByteArray>>(emptyList()) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val remaining = MAX_POST_IMAGES - images.size
    val loadPictures: (List<Uri>) -> Unit = { uris ->
        if (uris.isNotEmpty()) {
            loading = true
            error = null
            scope.launch {
                try {
                    require(images.size + uris.size <= MAX_POST_IMAGES) { "Choose up to five pictures per post." }
                    val loaded = withContext(Dispatchers.IO) { uris.map { readPhoto(context, it) } }
                    images = images + loaded
                } catch (cancelled: kotlinx.coroutines.CancellationException) {
                    throw cancelled
                } catch (exception: Exception) {
                    error = exception.message ?: "The selected pictures could not be loaded."
                } finally { loading = false }
            }
        }
    }
    val singlePicker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) loadPictures(listOf(uri))
    }
    val multiplePicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(maxItems = remaining.coerceAtLeast(2))
    ) { uris -> loadPictures(uris) }
    val enabled = !busy && !loading
    Column(Modifier.fillMaxWidth().imePadding().verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        SheetToolbar("New Post", if (busy) "Sharing…" else "Share", enabled && images.isNotEmpty(), onCancel) {
            onSave(description, images)
        }
        Text("Share something that feels worth remembering.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text("${images.size} of $MAX_POST_IMAGES pictures", style = MaterialTheme.typography.labelLarge)
        images.forEachIndexed { index, image ->
            Column {
                Photo(image, "Picture ${index + 1}", Modifier.fillMaxWidth().aspectRatio(4f / 3f))
                TextButton(enabled = enabled, onClick = { images = images.filterIndexed { position, _ -> position != index } }) {
                    Text("Remove picture ${index + 1}")
                }
            }
        }
        if (remaining > 0) {
            OutlinedButton(enabled = enabled, onClick = {
                val request = PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
                if (remaining == 1) singlePicker.launch(request) else multiplePicker.launch(request)
            }, modifier = Modifier.fillMaxWidth()) {
                Text(if (images.isEmpty()) "Choose pictures" else "Add pictures")
            }
        }
        if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        FormField("Caption", description, { description = it }, "What's happening?", Icons.Default.FormatQuote, !busy, 4)
    }
}
