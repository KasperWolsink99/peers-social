package nl.kasperwolsink.peers.app.ui

import android.graphics.Bitmap
import android.net.Uri
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.material3.LocalContentColor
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
import kotlin.math.max
import kotlin.math.roundToInt

private fun imagePolicyFrameTitle(frame: ImagePolicy.Frame) =
    if (frame == ImagePolicy.Frame.PROFILE) "Crop profile photo" else "Crop picture"

@Composable
fun CropDialog(uri: Uri, frame: ImagePolicy.Frame, onCancel: () -> Unit, onPrepared: (ByteArray) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var preview by remember(uri) { mutableStateOf<Bitmap?>(null) }
    var loadError by remember(uri) { mutableStateOf<String?>(null) }
    var error by remember(uri) { mutableStateOf<String?>(null) }
    var busy by remember(uri) { mutableStateOf(false) }
    var zoom by remember(uri) { mutableStateOf(1f) }
    var offset by remember(uri) { mutableStateOf(Offset.Zero) }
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
    val imageBitmap = remember(currentPreview) { currentPreview?.asImageBitmap() }
    val sourceWidth = currentPreview?.width?.toFloat() ?: 1f
    val sourceHeight = currentPreview?.height?.toFloat() ?: 1f

    fun clampOffset(candidate: Offset, scale: Float): Offset {
        if (frameSize.width == 0 || frameSize.height == 0) return Offset.Zero
        val maxX = max(0f, (sourceWidth * scale - frameSize.width) / 2f)
        val maxY = max(0f, (sourceHeight * scale - frameSize.height) / 2f)
        return Offset(candidate.x.coerceIn(-maxX, maxX), candidate.y.coerceIn(-maxY, maxY))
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
                    TextButton(onClick = { zoom = 1f; offset = Offset.Zero }, enabled = !busy && currentPreview != null) {
                        Text("Reset", color = Color.White)
                    }
                    TextButton(enabled = !busy && currentPreview != null && frameSize.width > 0, onClick = {
                        busy = true
                        error = null
                        scope.launch {
                            try {
                                val data = withContext(Dispatchers.IO) {
                                    val baseScale = max(frameSize.width / sourceWidth, frameSize.height / sourceHeight)
                                    val scale = baseScale * zoom
                                    val cropWidthPx = frameSize.width / scale
                                    val cropHeightPx = frameSize.height / scale
                                    val centerX = sourceWidth / 2f - offset.x / scale
                                    val centerY = sourceHeight / 2f - offset.y / scale
                                    val crop = ImagePolicy.Crop(
                                        left = (centerX - cropWidthPx / 2f) / sourceWidth,
                                        top = (centerY - cropHeightPx / 2f) / sourceHeight,
                                        width = cropWidthPx / sourceWidth,
                                        height = cropHeightPx / sourceHeight
                                    )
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
                    if (currentPreview == null) {
                        Text(message ?: "Loading photo…", color = Color.White, modifier = Modifier.align(Alignment.Center).padding(24.dp))
                    } else {
                        BoxWithConstraints(Modifier.fillMaxSize().padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 24.dp)) {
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
                            Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                                Box(
                                    Modifier.size(frameWidth, frameHeight)
                                        .clipToBounds()
                                        .onSizeChanged { frameSize = it }
                                        .pointerInput(currentPreview) {
                                            detectTransformGestures { centroid, pan, gestureZoom, _ ->
                                                val oldZoom = zoom
                                                val newZoom = (oldZoom * gestureZoom).coerceIn(1f, 5f)
                                                val baseScale = max(frameSize.width / sourceWidth, frameSize.height / sourceHeight)
                                                val oldScale = baseScale * oldZoom
                                                val newScale = baseScale * newZoom
                                                val centerX = frameSize.width / 2f
                                                val centerY = frameSize.height / 2f
                                                val imageX = (centroid.x - pan.x - centerX - offset.x) / oldScale
                                                val imageY = (centroid.y - pan.y - centerY - offset.y) / oldScale
                                                val candidate = Offset(
                                                    centroid.x - centerX - imageX * newScale,
                                                    centroid.y - centerY - imageY * newScale
                                                )
                                                zoom = newZoom
                                                offset = clampOffset(candidate, newScale)
                                            }
                                        }
                                ) {
                                    Canvas(Modifier.fillMaxSize()) {
                                        val bitmap = imageBitmap ?: return@Canvas
                                        val baseScale = max(size.width / sourceWidth, size.height / sourceHeight)
                                        val scale = baseScale * zoom
                                        val drawWidth = sourceWidth * scale
                                        val drawHeight = sourceHeight * scale
                                        val left = (size.width - drawWidth) / 2f + offset.x
                                        val top = (size.height - drawHeight) / 2f + offset.y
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
                                Spacer(Modifier.height(14.dp))
                                Text("Pinch to zoom and drag to reposition", color = Color.White.copy(alpha = 0.7f), style = MaterialTheme.typography.bodySmall)
                                error?.let { Text(it, color = Color(0xFFFF6B6B), style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(horizontal = 24.dp, vertical = 6.dp)) }
                            }
                        }
                    }
                }
            }
        }
    }
}
