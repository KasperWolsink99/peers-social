package nl.kasperwolsink.peers.application.domain

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapRegionDecoder
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

class InvalidImage : IllegalArgumentException("The selected image could not be processed.")

object ImagePolicy {
    const val MAXIMUM_BYTES = 2 * 1024 * 1024
    const val PREVIEW_MAX_EDGE = 2048

    enum class Frame(val width: Int, val height: Int) {
        POST(1200, 1500), PROFILE(512, 512);

        val aspectRatio: Float get() = width.toFloat() / height
    }

    /** Normalized crop rectangle in the oriented source image. */
    data class Crop(val left: Float, val top: Float, val width: Float, val height: Float)

    fun defaultCrop(sourceWidth: Int, sourceHeight: Int, frame: Frame): Crop {
        val fill = max(frame.width.toFloat() / sourceWidth, frame.height.toFloat() / sourceHeight)
        val width = frame.width / fill / sourceWidth
        val height = frame.height / fill / sourceHeight
        return Crop((1f - width) / 2f, (1f - height) / 2f, width, height)
    }

    private fun bounds(open: () -> InputStream): BitmapFactory.Options {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        open().use { BitmapFactory.decodeStream(it, null, options) }
        if (options.outWidth <= 0 || options.outHeight <= 0) throw InvalidImage()
        return options
    }

    private fun orientation(open: () -> InputStream) = try {
        val value = open().use { ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1) }
        if (value in 1..8) value else 1
    } catch (_: java.io.IOException) { 1 }

    private fun BitmapFactory.Options.matches(frame: Frame) =
        outMimeType == "image/jpeg" && outWidth == frame.width && outHeight == frame.height

    private fun validate(crop: Crop, sourceWidth: Int, sourceHeight: Int, frame: Frame) {
        if (!crop.left.isFinite() || !crop.top.isFinite() || !crop.width.isFinite() || !crop.height.isFinite()) throw InvalidImage()
        if (crop.width <= 0f || crop.height <= 0f) throw InvalidImage()
        val epsilon = 1e-4f
        if (crop.left < -epsilon || crop.top < -epsilon || crop.width <= 0f || crop.height <= 0f ||
            crop.left + crop.width > 1f + epsilon || crop.top + crop.height > 1f + epsilon) throw InvalidImage()
        val cropWidth = crop.width * sourceWidth
        val cropHeight = crop.height * sourceHeight
        if (abs(cropWidth / cropHeight - frame.aspectRatio) > frame.aspectRatio * 0.005f) throw InvalidImage()
    }

    private fun clamped(crop: Crop) = Crop(
        crop.left.coerceIn(0f, 1f),
        crop.top.coerceIn(0f, 1f),
        crop.width.coerceAtMost(1f - crop.left.coerceIn(0f, 1f)),
        crop.height.coerceAtMost(1f - crop.top.coerceIn(0f, 1f)),
    )

    data class Preview(val bitmap: Bitmap, val sourceWidth: Int, val sourceHeight: Int)

    /** Decodes a downsampled, upright preview bitmap for the crop editor. */
    fun preview(open: () -> InputStream, maxEdge: Int = PREVIEW_MAX_EDGE): Preview {
        val bounds = bounds(open)
        val orientation = orientation(open)
        val rotated = orientation in 5..8
        val width = if (rotated) bounds.outHeight else bounds.outWidth
        val height = if (rotated) bounds.outWidth else bounds.outHeight
        var sample = 1
        while (max(width / sample, height / sample) > maxEdge) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val decoded = open().use { BitmapFactory.decodeStream(it, null, options) } ?: throw InvalidImage()
        if (orientation == 1) return Preview(decoded, width, height)
        val matrix = orientationMatrix(decoded.width, decoded.height, orientation)
        return try {
            Preview(Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true), width, height)
        } finally {
            if (!decoded.isRecycled) decoded.recycle()
        }
    }

    fun preview(data: ByteArray, maxEdge: Int = PREVIEW_MAX_EDGE): Preview =
        preview({ ByteArrayInputStream(data) }, maxEdge)

    private fun orientationMatrix(sourceWidth: Int, sourceHeight: Int, orientation: Int): Matrix {
        val matrix = Matrix()
        when (orientation) {
            2 -> matrix.setScale(-1f, 1f)
            3 -> matrix.setRotate(180f)
            4 -> matrix.setScale(1f, -1f)
            5 -> { matrix.setRotate(90f); matrix.postScale(-1f, 1f) }
            6 -> matrix.setRotate(90f)
            7 -> { matrix.setRotate(-90f); matrix.postScale(-1f, 1f) }
            8 -> matrix.setRotate(-90f)
        }
        val bounds = RectF(0f, 0f, sourceWidth.toFloat(), sourceHeight.toFloat())
        matrix.mapRect(bounds)
        matrix.postTranslate(-bounds.left, -bounds.top)
        return matrix
    }

    fun prepare(data: ByteArray, frame: Frame, crop: Crop): ByteArray =
        prepare(frame, { ByteArrayInputStream(data) }, crop)

    fun prepare(frame: Frame, open: () -> InputStream, crop: Crop): ByteArray {
        val bounds = bounds(open)
        val orientation = orientation(open)
        val rotated = orientation in 5..8
        val width = if (rotated) bounds.outHeight else bounds.outWidth
        val height = if (rotated) bounds.outWidth else bounds.outHeight
        validate(crop, width, height, frame)
        val safeCrop = clamped(crop)
        if (safeCrop.width <= 0f || safeCrop.height <= 0f) throw InvalidImage()
        val cropWidth = safeCrop.width * width
        val cropHeight = safeCrop.height * height
        // Keep enough detail on the cropped area while bounding panoramic decodes.
        var sample = 1
        while (cropWidth / sample / 2 >= frame.width && cropHeight / sample / 2 >= frame.height) {
            sample *= 2
        }
        if (width.toLong() * height / sample / sample > 8_000_000L) {
            val region = RectF(safeCrop.left * width, safeCrop.top * height,
                (safeCrop.left + safeCrop.width) * width, (safeCrop.top + safeCrop.height) * height)
            val inverse = Matrix()
            if (!orientationMatrix(bounds.outWidth, bounds.outHeight, orientation).invert(inverse)) throw InvalidImage()
            inverse.mapRect(region)
            val raw = pixelRect(region, bounds.outWidth, bounds.outHeight)
            decodeRegion(open, raw, sample)?.let {
                return render(it, orientation, frame, Crop(0f, 0f, 1f, 1f))
            }
            // Some formats only support whole-image decoding.
            while (width.toLong() * height / sample / sample > 8_000_000L) sample *= 2
        }
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val decoded = open().use { BitmapFactory.decodeStream(it, null, options) } ?: throw InvalidImage()
        return render(decoded, orientation, frame, safeCrop)
    }

    @Suppress("DEPRECATION") // The stream-only overload requires API 31.
    private fun decodeRegion(open: () -> InputStream, rect: Rect, sample: Int): Bitmap? = try {
        open().use { stream ->
            val decoder = BitmapRegionDecoder.newInstance(stream, false)
            try {
                decoder?.decodeRegion(rect, BitmapFactory.Options().apply { inSampleSize = sample })
            } finally { decoder?.recycle() }
        }
    } catch (_: java.io.IOException) { null }

    private fun render(decoded: Bitmap, orientation: Int, frame: Frame, crop: Crop): ByteArray {
        val source = if (orientation == 1) decoded else Bitmap.createBitmap(decoded, 0, 0,
            decoded.width, decoded.height, orientationMatrix(decoded.width, decoded.height, orientation), true)
        if (source !== decoded) decoded.recycle()
        val target = try {
            cropToFrame(source, frame, crop)
        } finally { source.recycle() }
        return try { encode(target) } finally { target.recycle() }
    }

    private fun pixelRect(region: RectF, width: Int, height: Int): Rect {
        val left = region.left.roundToInt().coerceIn(0, width - 1)
        val top = region.top.roundToInt().coerceIn(0, height - 1)
        return Rect(left, top, region.right.roundToInt().coerceIn(left + 1, width),
            region.bottom.roundToInt().coerceIn(top + 1, height))
    }

    private fun cropToFrame(source: Bitmap, frame: Frame, crop: Crop): Bitmap {
        val rect = pixelRect(RectF(crop.left * source.width, crop.top * source.height,
            (crop.left + crop.width) * source.width, (crop.top + crop.height) * source.height),
            source.width, source.height)
        // Isolate the crop so filtered scaling cannot sample pixels outside its edges.
        val cropped = if (rect.width() == source.width && rect.height() == source.height) source
            else Bitmap.createBitmap(source, rect.left, rect.top, rect.width(), rect.height())
        try {
            val target = Bitmap.createBitmap(frame.width, frame.height, Bitmap.Config.ARGB_8888)
            target.eraseColor(Color.WHITE)
            Canvas(target).drawBitmap(cropped, null, Rect(0, 0, frame.width, frame.height),
                Paint(Paint.FILTER_BITMAP_FLAG))
            return target
        } finally {
            if (cropped !== source) cropped.recycle()
        }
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

    fun requirePrepared(data: ByteArray, frame: Frame) {
        if (!accepts(data, frame)) throw InvalidImage()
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
