package nl.kasperwolsink.peers.app.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.border
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

val Accent = Color(0xFF644DF2)
@Composable
fun PeersTheme(content: @Composable () -> Unit) {
    val colors = if (isSystemInDarkTheme()) darkColorScheme(primary = Accent, background = Color(0xFF000000), surface = Color(0xFF1C1C1E), onSurfaceVariant = Color(0xFF98989F))
    else lightColorScheme(primary = Accent, background = Color(0xFFF2F2F7), surface = Color.White, onSurfaceVariant = Color(0xFF8E8E93))
    MaterialTheme(colorScheme = colors, typography = Typography(
        headlineLarge = androidx.compose.ui.text.TextStyle(fontSize = 34.sp, lineHeight = 41.sp, fontWeight = FontWeight.Bold),
        titleLarge = androidx.compose.ui.text.TextStyle(fontSize = 22.sp, lineHeight = 28.sp, fontWeight = FontWeight.Bold),
        bodyLarge = androidx.compose.ui.text.TextStyle(fontSize = 17.sp, lineHeight = 23.sp),
        bodyMedium = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, lineHeight = 20.sp),
        labelSmall = androidx.compose.ui.text.TextStyle(fontSize = 12.sp, lineHeight = 16.sp)
    ), shapes = Shapes(medium = RoundedCornerShape(18.dp), large = RoundedCornerShape(28.dp))) {
        Box(Modifier.fillMaxSize().background(colors.background).background(Brush.radialGradient(
            colors = listOf(Accent.copy(alpha = .10f), Color.Transparent),
            center = androidx.compose.ui.geometry.Offset(1000f, 0f), radius = 1000f
        ))) {
            CompositionLocalProvider(LocalContentColor provides colors.onBackground, content = content)
        }
    }
}

@Composable
fun StatusScreen(title: String, message: String = "", action: String? = null, onAction: () -> Unit = {}) {
    Column(Modifier.fillMaxSize().safeDrawingPadding().padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(18.dp))
        if (message.isNotEmpty()) Text(message, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        if (action == null) CircularProgressIndicator() else Button(onClick = onAction) { Text(action) }
    }
}

@Composable
fun Photo(data: ByteArray?, description: String, modifier: Modifier = Modifier) {
    val bitmap by produceState<androidx.compose.ui.graphics.ImageBitmap?>(null, data) {
        value = withContext(Dispatchers.Default) {
            data?.let {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(it, 0, it.size, bounds)
                val options = BitmapFactory.Options().apply {
                    inSampleSize = 1
                    while (bounds.outWidth / inSampleSize > 1600 || bounds.outHeight / inSampleSize > 1600) inSampleSize *= 2
                }
                BitmapFactory.decodeByteArray(it, 0, it.size, options)?.asImageBitmap()
            }
        }
    }
    val image = bitmap
    if (image != null) Image(image, description, modifier, contentScale = ContentScale.Crop)
    else Box(modifier.background(MaterialTheme.colorScheme.primary.copy(alpha = .12f)), contentAlignment = Alignment.Center) { Text(description, Modifier.padding(12.dp)) }
}

@Composable
fun Avatar(name: String, data: ByteArray?, size: Int = 48) {
    Box(Modifier.size(size.dp).shadow(8.dp, CircleShape, ambientColor = Accent.copy(alpha = .22f), spotColor = Accent.copy(alpha = .22f)).border(1.dp, Color.White.copy(alpha = .7f), CircleShape).clip(CircleShape).background(Brush.linearGradient(listOf(Accent, Color(0xFFBA59F0)))), contentAlignment = Alignment.Center) {
        if (data != null) Photo(data, "$name's profile", Modifier.fillMaxSize())
        else Text(name.split(' ').filter { it.isNotBlank() }.take(2).map { it.first() }.joinToString("").uppercase().ifEmpty { "P" }, color = Color.White, fontSize = (size * .34).sp, fontWeight = FontWeight.Bold)
    }
}

@Composable
fun EmptyState(title: String, message: String, action: String? = null, onAction: () -> Unit = {}) {
    Column(Modifier.fillMaxWidth().padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        Text(message, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        if (action != null) Button(onClick = onAction) { Text(action) }
    }
}
