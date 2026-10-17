package nl.kasperwolsink.peers.application.domain

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream

class InvalidImage : IllegalArgumentException("Choose a supported image within the size and dimension limits.")

/** Normalize before signing. Never re-encode another author's signed bytes. */
object ImagePolicy {
    const val MAXIMUM_BYTES = 2 * 1024 * 1024

    private fun bounds(data: ByteArray, limit: Int): BitmapFactory.Options {
        if (data.isEmpty() || data.size > limit) throw InvalidImage()
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, options)
        val w = options.outWidth
        val h = options.outHeight
        if (w <= 0 || h <= 0 || w > 20_000 || h > 20_000 || w.toLong() * h > 80_000_000) throw InvalidImage()
        return options
    }

    private fun decode(data: ByteArray, bounds: BitmapFactory.Options, edge: Int): Bitmap {
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= edge) sample *= 2
        return BitmapFactory.decodeByteArray(data, 0, data.size,
            BitmapFactory.Options().apply { inSampleSize = sample }) ?: throw InvalidImage()
    }

    fun prepare(data: ByteArray, edge: Int): ByteArray {
        val bounds = bounds(data, 12 * 1024 * 1024)
        var bitmap = decode(data, bounds, edge)
        try {
            if (maxOf(bounds.outWidth, bounds.outHeight) <= edge && data.size <= 256 * 1024) return data
            val orientation = runCatching {
                ExifInterface(ByteArrayInputStream(data)).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)
            }.getOrDefault(1)
            val matrix = Matrix().apply {
                when (orientation) {
                    2 -> setScale(-1f, 1f)
                    3 -> setRotate(180f)
                    4 -> setScale(1f, -1f)
                    5 -> { setRotate(90f); postScale(-1f, 1f) }
                    6 -> setRotate(90f)
                    7 -> { setRotate(-90f); postScale(-1f, 1f) }
                    8 -> setRotate(-90f)
                }
            }
            fun replace(next: Bitmap) {
                if (next !== bitmap) { bitmap.recycle(); bitmap = next }
            }
            replace(Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true))
            val scale = minOf(1.0, edge.toDouble() / maxOf(bitmap.width, bitmap.height))
            replace(Bitmap.createScaledBitmap(bitmap, maxOf(1, (bitmap.width * scale).toInt()),
                maxOf(1, (bitmap.height * scale).toInt()), true))
            val output = ByteArrayOutputStream()
            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 80, output) || output.size() > MAXIMUM_BYTES) throw InvalidImage()
            return output.toByteArray()
        } finally { bitmap.recycle() }
    }

    fun accepts(data: ByteArray, edge: Int): Boolean = try {
        val bounds = bounds(data, MAXIMUM_BYTES)
        if (maxOf(bounds.outWidth, bounds.outHeight) > edge) false
        else { decode(data, bounds, edge).recycle(); true }
    } catch (_: Exception) { false }
}
