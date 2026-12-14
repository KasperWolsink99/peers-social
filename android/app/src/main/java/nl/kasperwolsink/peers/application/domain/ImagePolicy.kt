package nl.kasperwolsink.peers.application.domain

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream

class InvalidImage : IllegalArgumentException("The selected image could not be processed.")

object ImagePolicy {
    const val MAXIMUM_BYTES = 2 * 1024 * 1024
    enum class Frame(val width: Int, val height: Int) {
        POST(1200, 1500), PROFILE(512, 512);

        val aspectRatio: Float get() = width.toFloat() / height
    }

    private fun bounds(open: () -> InputStream): BitmapFactory.Options {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        open().use { BitmapFactory.decodeStream(it, null, options) }
        if (options.outWidth <= 0 || options.outHeight <= 0) throw InvalidImage()
        return options
    }

    private fun orientation(open: () -> InputStream) = try {
        open().use { ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1) }
    } catch (_: java.io.IOException) { 1 }

    private fun BitmapFactory.Options.matches(frame: Frame) =
        outMimeType == "image/jpeg" && outWidth == frame.width && outHeight == frame.height

    fun prepare(data: ByteArray, frame: Frame): ByteArray {
        // Picker previews are already encoded. Sign exactly the bytes the user saw.
        val open = { ByteArrayInputStream(data) }
        if (accepts(data, frame) && orientation(open) in 0..1) return data
        return prepare(frame, open)
    }

    fun prepare(frame: Frame, open: () -> InputStream): ByteArray {
        val bounds = bounds(open)
        val orientation = orientation(open)
        val rotated = orientation in 5..8
        val width = if (rotated) bounds.outHeight else bounds.outWidth
        val height = if (rotated) bounds.outWidth else bounds.outHeight
        // Keep enough detail on the cropped axis while bounding panoramic decodes.
        var sample = 1
        while (width / sample / 2 >= frame.width && height / sample / 2 >= frame.height ||
            width.toLong() * height / sample / sample > 8_000_000L) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val source = open().use { BitmapFactory.decodeStream(it, null, options) } ?: throw InvalidImage()
        val target = try {
            centerCrop(source, frame, orientation, rotated)
        } finally { source.recycle() }
        return try { encode(target) } finally { target.recycle() }
    }

    private fun centerCrop(source: Bitmap, frame: Frame, orientation: Int, rotated: Boolean): Bitmap {
        val target = Bitmap.createBitmap(frame.width, frame.height, Bitmap.Config.ARGB_8888)
        val transform = Matrix().apply {
            when (orientation) {
                2 -> setScale(-1f, 1f)
                3 -> setRotate(180f)
                4 -> setScale(1f, -1f)
                5 -> { setRotate(90f); postScale(-1f, 1f) }
                6 -> setRotate(90f)
                7 -> { setRotate(-90f); postScale(-1f, 1f) }
                8 -> setRotate(-90f)
            }
            preTranslate(-source.width / 2f, -source.height / 2f)
            val scale = maxOf(frame.width.toFloat() / (if (rotated) source.height else source.width),
                frame.height.toFloat() / (if (rotated) source.width else source.height))
            postScale(scale, scale)
            postTranslate(frame.width / 2f, frame.height / 2f)
        }
        target.eraseColor(Color.WHITE)
        Canvas(target).drawBitmap(source, transform, Paint(Paint.FILTER_BITMAP_FLAG))
        return target
    }

    private fun encode(bitmap: Bitmap): ByteArray {
        val output = ByteArrayOutputStream()
        var best: ByteArray? = null
        var low = 0
        var high = 95
        var quality = high
        while (low <= high) {
            output.reset()
            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, quality, output)) throw InvalidImage()
            if (output.size() <= MAXIMUM_BYTES) {
                best = output.toByteArray()
                low = quality + 1
            } else high = quality - 1
            quality = (low + high) / 2
        }
        return best ?: throw InvalidImage()
    }

    fun accepts(data: ByteArray, frame: Frame): Boolean {
        if (data.size > MAXIMUM_BYTES) return false
        val open = { ByteArrayInputStream(data) }
        return try {
            // Signed images use their stored pixel layout, regardless of EXIF.
            if (!bounds(open).matches(frame)) return false
            val bitmap = BitmapFactory.decodeByteArray(data, 0, data.size) ?: return false
            bitmap.recycle()
            true
        } catch (_: Exception) { false }
    }
}
