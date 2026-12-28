package nl.kasperwolsink.peers.app.ui

import android.content.Context
import android.net.Uri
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
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import nl.kasperwolsink.peers.application.domain.*

@Composable
private fun PhotoPicker(enabled: Boolean, label: String = "Change photo", large: Boolean = false, onPhoto: (ByteArray) -> Unit) {
    var pendingUri by remember { mutableStateOf<Uri?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) pendingUri = uri
    }
    val launch = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
    if (large) {
        OutlinedButton(onClick = launch, enabled = enabled, modifier = Modifier.fillMaxWidth().height(220.dp), shape = RoundedCornerShape(24.dp), border = BorderStroke(1.dp, Accent.copy(alpha = .25f)), colors = ButtonDefaults.outlinedButtonColors(containerColor = Accent.copy(alpha = .07f))) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Icon(Icons.Default.AddPhotoAlternate, null, Modifier.size(48.dp))
                Text("Choose a photo", style = MaterialTheme.typography.titleLarge)
                Text("Tap to browse your photo library", color = Accent.copy(alpha = .6f))
            }
        }
    } else TextButton(enabled = enabled, onClick = launch) { Text(label, fontWeight = FontWeight.SemiBold) }
    error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
    pendingUri?.let { uri ->
        CropDialog(uri = uri, frame = ImagePolicy.Frame.PROFILE, onCancel = { pendingUri = null }, onPrepared = {
            pendingUri = null
            error = null
            onPhoto(it)
        })
    }
}

fun PostVisibility.title(): String = when (this) {
    PostVisibility.FRIENDS -> "Friends"
    PostVisibility.FRIENDS_OF_FRIENDS -> "Friends of friends"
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
private fun FormField(title: String, limit: TextLimit, value: String, onChange: (String) -> Unit, placeholder: String, icon: ImageVector, enabled: Boolean, lines: Int = 1) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title.uppercase(), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, fontWeight = FontWeight.Bold)
        val count = limit.count(value)
        TextField(value, onChange, isError = count > limit.maximum,
            supportingText = { Text("$count / ${limit.maximum}") }, placeholder = { Text(placeholder) }, leadingIcon = { Icon(icon, null, tint = Accent) }, enabled = enabled, minLines = lines, singleLine = lines == 1,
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
    var visibility by rememberSaveable(profile?.id) { mutableStateOf(profile?.postVisibility ?: PostVisibility.NEW_PROFILE_DEFAULT) }
    var image by remember { mutableStateOf<ByteArray?>(null) }
    Column(Modifier.fillMaxWidth().safeDrawingPadding().imePadding().verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        if (profile == null) {
            Icon(Icons.Default.People, null, tint = Accent, modifier = Modifier.size(58.dp).background(Accent.copy(alpha = .12f), RoundedCornerShape(18.dp)).padding(14.dp))
            Text("Welcome to Peers", style = MaterialTheme.typography.headlineLarge)
        } else SheetToolbar("Edit Profile", "Save", !busy && TextLimit.BIO.accepts(bio), { onCancel?.invoke() }, { onSave(username, name, bio, visibility, image) })
        if (profile == null) Text("Create a profile so the people around you know who they're sharing with.")
        Column(Modifier.fillMaxWidth().background(if (profile != null) MaterialTheme.colorScheme.surface else Color.Transparent, RoundedCornerShape(12.dp)).padding(20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Avatar(name.ifEmpty { "You" }, image ?: photo, if (profile == null) 96 else 104)
            PhotoPicker(!busy, if (profile == null) "Add profile photo" else "Change photo") { image = it }
        }
        if (profile == null) {
            FormField("Username", TextLimit.USERNAME, username, { username = it }, "yourhandle", Icons.Default.AlternateEmail, !busy)
            FormField("Name", TextLimit.NAME, name, { name = it }, "Your name", Icons.Default.Person, !busy)
        }
        FormField("Bio", TextLimit.BIO, bio, { bio = it }, "A little about you", Icons.Default.Subject, !busy, 3)
        if (profile == null) VisibilityPicker(visibility, !busy) { visibility = it }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        if (profile == null) Button(shape = RoundedCornerShape(18.dp), onClick = { onSave(username, name, bio, visibility, image) }, enabled = !busy && TextLimit.USERNAME.accepts(username) && TextLimit.NAME.accepts(name) && TextLimit.BIO.accepts(bio), modifier = Modifier.fillMaxWidth()) { Text(if (busy) "Saving…" else if (profile == null) "Create my profile" else "Save") }

    }
}

internal fun needsPostDiscardConfirmation(caption: String, hasPictures: Boolean): Boolean =
    hasPictures || caption.isNotEmpty()

@Composable
fun PostForm(busy: Boolean, onCancel: () -> Unit, onSave: (String, List<ByteArray>) -> Unit) {
    var description by rememberSaveable { mutableStateOf("") }
    var images by remember { mutableStateOf<List<ByteArray>>(emptyList()) }
    var pendingCrops by remember { mutableStateOf<List<Uri>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    val remaining = MAX_POST_IMAGES - images.size
    val selectPictures: (List<Uri>) -> Unit = { uris ->
        if (uris.isNotEmpty()) {
            if (images.size + uris.size > MAX_POST_IMAGES) {
                error = "Choose up to five pictures per post."
            } else {
                error = null
                pendingCrops = uris
            }
        }
    }
    val singlePicker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) selectPictures(listOf(uri))
    }
    val multiplePicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(maxItems = remaining.coerceAtLeast(2))
    ) { uris -> selectPictures(uris) }
    val enabled = !busy
    var confirmingDiscard by rememberSaveable { mutableStateOf(false) }
    fun requestCancel() {
        if (busy) return
        if (needsPostDiscardConfirmation(description, images.isNotEmpty() || pendingCrops.isNotEmpty())) {
            confirmingDiscard = true
        } else {
            onCancel()
        }
    }

    Dialog(
        onDismissRequest = ::requestCancel,
        properties = DialogProperties(usePlatformDefaultWidth = false, dismissOnClickOutside = false)
    ) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.imePadding().padding(horizontal = 24.dp)) {
                SheetToolbar("New Post", if (busy) "Sharing…" else "Share", enabled && images.isNotEmpty() && TextLimit.DESCRIPTION.accepts(description), ::requestCancel) {
                    onSave(description, images)
                }
                Column(
                    Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(vertical = 18.dp),
                    verticalArrangement = Arrangement.spacedBy(18.dp)
                ) {
                    Text("Share something that feels worth remembering.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("${images.size} of $MAX_POST_IMAGES pictures", style = MaterialTheme.typography.labelLarge)
                    images.forEachIndexed { index, image ->
                        Column {
                            Photo(image, "Picture ${index + 1}", Modifier.fillMaxWidth().aspectRatio(ImagePolicy.Frame.POST.aspectRatio))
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
                    error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                    FormField("Caption", TextLimit.DESCRIPTION, description, { description = it }, "What's happening?", Icons.Default.FormatQuote, !busy, 4)
                    pendingCrops.firstOrNull()?.let { uri ->
                        CropDialog(uri = uri, frame = ImagePolicy.Frame.POST, onCancel = { pendingCrops = emptyList() },
                            onSkip = if (pendingCrops.size > 1) ({ pendingCrops = pendingCrops.drop(1) }) else null,
                            onPrepared = { data ->
                                images = images + data
                                pendingCrops = pendingCrops.drop(1)
                                error = null
                            }
                        )
                    }
                }
            }
        }
        if (confirmingDiscard) {
            AlertDialog(
                onDismissRequest = { confirmingDiscard = false },
                title = { Text("Discard post?") },
                text = { Text("Your changes will be lost.") },
                confirmButton = {
                    TextButton(onClick = onCancel, enabled = !busy) {
                        Text("Discard", color = MaterialTheme.colorScheme.error)
                    }
                },
                dismissButton = {
                    TextButton(onClick = { confirmingDiscard = false }) { Text("Keep editing") }
                }
            )
        }
    }
}
