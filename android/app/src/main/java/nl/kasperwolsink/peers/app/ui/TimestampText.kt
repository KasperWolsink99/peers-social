package nl.kasperwolsink.peers.app.ui

import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import kotlinx.coroutines.delay
import java.text.DateFormat
import java.text.SimpleDateFormat
import java.time.Instant
import java.time.ZoneId
import java.util.Date
import java.util.Locale

fun relativeTime(time: Long, now: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String {
    val day = Instant.ofEpochMilli(time).atZone(zone).toLocalDate()
    val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
    if (day == today) {
        val seconds = ((now - time) / 1000).coerceAtLeast(0)
        if (seconds < 60) return "Just now"
        if (seconds < 3600) return "${seconds / 60}m ago"
        return "${seconds / 3600}h ago"
    }
    if (day == today.minusDays(1)) return "Yesterday"
    val pattern = if (day.year == today.year) "d MMM" else "d MMM yyyy"
    return SimpleDateFormat(pattern, locale).format(Date(time))
}

private fun absoluteTime(time: Long): String = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(time))

@Composable
fun rememberRelativeTime(time: Long): String {
    val now by produceState(System.currentTimeMillis(), time) {
        while (true) {
            val current = System.currentTimeMillis()
            value = current
            delay(60_000L - current % 60_000L)
        }
    }
    return relativeTime(time, now)
}

@Composable
fun RelativeTime(time: Long, prefix: String = "", modifier: Modifier = Modifier, style: TextStyle = LocalTextStyle.current, color: Color = Color.Unspecified, fontWeight: FontWeight? = null) {
    val label = rememberRelativeTime(time)
    Text(prefix + label, modifier.clearAndSetSemantics { contentDescription = prefix + absoluteTime(time) }, style = style, color = color, fontWeight = fontWeight)
}
