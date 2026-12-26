package nl.kasperwolsink.peers.app.ui

import android.net.Uri
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import nl.kasperwolsink.peers.application.domain.ImagePolicy
import nl.kasperwolsink.peers.application.domain.InvalidImage
import kotlin.math.roundToInt

private fun imagePolicyFrameTitle(frame: ImagePolicy.Frame) =
    if (frame == ImagePolicy.Frame.PROFILE) "Crop profile photo" else "Crop picture"

@Composable
fun CropDialog(uri: Uri, frame: ImagePolicy.Frame, onCancel: () -> Unit,
               onSkip: (() -> Unit)? = null, onPrepared: (ByteArray) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var preview by remember(uri) { mutableStateOf<ImagePolicy.Preview?>(null) }
    var loadError by remember(uri) { mutableStateOf<String?>(null) }
    var error by remember(uri) { mutableStateOf<String?>(null) }
    var busy by remember(uri) { mutableStateOf(false) }
    var zoom by remember(uri) { mutableStateOf(1f) }
    var center by remember(uri) { mutableStateOf(Offset(0.5f, 0.5f)) }
    var frameSize by remember { mutableStateOf(IntSize.Zero) }

    LaunchedEffect(uri) {
        try {
            preview = withContext(Dispatchers.IO) {
                ImagePolicy.preview(open = { context.contentResolver.openInputStream(uri) ?: throw InvalidImage() })
            }
            loadError = null
        } catch (exception: Exception) {
            loadError = exception.message ?: "The selected photo could not be loaded."
        }
    }

    val currentPreview = preview
    val imageBitmap = remember(currentPreview) { currentPreview?.bitmap?.asImageBitmap() }
    val initial = currentPreview?.let { ImagePolicy.defaultCrop(it.sourceWidth, it.sourceHeight, frame) }

    fun selection(base: ImagePolicy.Crop): ImagePolicy.Crop {
        val width = base.width / zoom
        val height = base.height / zoom
        return ImagePolicy.Crop(center.x - width / 2, center.y - height / 2, width, height)
    }

    Dialog(
        onDismissRequest = { if (!busy) onCancel() },
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)
    ) {
        Box(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding()) {
            Column(Modifier.fillMaxSize()) {
                Row(Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    TextButton(enabled = !busy, onClick = onCancel) { Text("Cancel", color = Color.White) }
                    Text(imagePolicyFrameTitle(frame), modifier = Modifier.weight(1f), color = Color.White, fontWeight = FontWeight.SemiBold)
                    TextButton(onClick = { zoom = 1f; center = Offset(0.5f, 0.5f) }, enabled = !busy && currentPreview != null) {
                        Text("Reset", color = Color.White)
                    }
                    TextButton(enabled = !busy && initial != null && frameSize.width > 0, onClick = {
                        val crop = selection(initial ?: return@TextButton)
                        busy = true
                        error = null
                        scope.launch {
                            try {
                                val data = withContext(Dispatchers.IO) {
                                    ImagePolicy.prepare(frame, {
                                        context.contentResolver.openInputStream(uri) ?: throw InvalidImage()
                                    }, crop)
                                }
                                onPrepared(data)
                            } catch (exception: Exception) {
                                error = exception.message ?: "The selected photo could not be processed."
                            } finally { busy = false }
                        }
                    }) { Text(if (busy) "Preparing…" else "Done", color = Color.White, fontWeight = FontWeight.Bold) }
                }

                Box(Modifier.fillMaxSize()) {
                    val message = loadError ?: error
                    if (currentPreview == null || initial == null) {
                        Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
                            Text(message ?: "Loading photo…", color = Color.White, modifier = Modifier.padding(24.dp))
                            if (loadError != null && onSkip != null) {
                                TextButton(onClick = onSkip) { Text("Skip picture", color = Color.White) }
                            }
                        }
                    } else {
                        Column(Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 8.dp),
                            horizontalAlignment = Alignment.CenterHorizontally) {
                            BoxWithConstraints(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                                val availableWidth = maxWidth
                                val availableHeight = maxHeight
                                val ratio = frame.aspectRatio
                                val frameWidth: androidx.compose.ui.unit.Dp
                                val frameHeight: androidx.compose.ui.unit.Dp
                                if (availableWidth / ratio <= availableHeight) {
                                    frameWidth = availableWidth
                                    frameHeight = availableWidth / ratio
                                } else {
                                    frameHeight = availableHeight
                                    frameWidth = availableHeight * ratio
                                }
                                Box(
                                    Modifier.size(frameWidth, frameHeight)
                                        .clipToBounds()
                                        .onSizeChanged { frameSize = it }
                                        .pointerInput(currentPreview, busy) {
                                            if (busy) return@pointerInput
                                            detectTransformGestures { centroid, pan, gestureZoom, _ ->
                                                val old = selection(initial)
                                                zoom = (zoom * gestureZoom).coerceIn(1f, 5f)
                                                val width = (initial.width / zoom).coerceAtMost(1f)
                                                val height = (initial.height / zoom).coerceAtMost(1f)
                                                val x = centroid.x / size.width
                                                val y = centroid.y / size.height
                                                // Keep the source point under the pinch centroid.
                                                center = Offset(
                                                    (old.left + x * old.width - (x + pan.x / size.width - 0.5f) * width)
                                                        .coerceIn(width / 2, 1f - width / 2),
                                                    (old.top + y * old.height - (y + pan.y / size.height - 0.5f) * height)
                                                        .coerceIn(height / 2, 1f - height / 2)
                                                )
                                            }
                                        }
                                ) {
                                    Canvas(Modifier.fillMaxSize()) {
                                        val bitmap = imageBitmap ?: return@Canvas
                                        val crop = selection(initial)
                                        val drawWidth = size.width / crop.width
                                        val drawHeight = size.height / crop.height
                                        val left = -crop.left * drawWidth
                                        val top = -crop.top * drawHeight
                                        drawImage(
                                            image = bitmap,
                                            dstOffset = IntOffset(left.roundToInt(), top.roundToInt()),
                                            dstSize = IntSize(drawWidth.roundToInt().coerceAtLeast(1), drawHeight.roundToInt().coerceAtLeast(1)),
                                            filterQuality = FilterQuality.Medium
                                        )
                                        val gridColor = Color.White.copy(alpha = 0.45f)
                                        for (index in 1..2) {
                                            val x = size.width * index / 3f
                                            val y = size.height * index / 3f
                                            drawLine(gridColor, Offset(x, 0f), Offset(x, size.height), strokeWidth = 1.dp.toPx())
                                            drawLine(gridColor, Offset(0f, y), Offset(size.width, y), strokeWidth = 1.dp.toPx())
                                        }
                                    }
                                    Box(Modifier.fillMaxSize().border(2.dp, Color.White))
                                }
                            }
                            if (onSkip != null) {
                                TextButton(enabled = !busy, onClick = onSkip) { Text("Skip picture", color = Color.White) }
                            } else {
                                Spacer(Modifier.height(14.dp))
                            }
                            Text("Pinch to zoom and drag to reposition", color = Color.White.copy(alpha = 0.7f), style = MaterialTheme.typography.bodySmall)
                            error?.let { Text(it, color = Color(0xFFFF6B6B), style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 24.dp, vertical = 6.dp)) }
                        }
                    }
                }
            }
        }
    }
}
