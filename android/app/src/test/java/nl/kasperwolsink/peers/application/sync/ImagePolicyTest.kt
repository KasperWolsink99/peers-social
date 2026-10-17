package nl.kasperwolsink.peers.application.sync

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.ByteArrayOutputStream
import nl.kasperwolsink.peers.application.domain.ImagePolicy
import nl.kasperwolsink.peers.application.domain.InvalidImage
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ImagePolicyTest {
    @Test fun smallValidImageIsPreservedAndInvalidFilesAreRejected() {
        assertArrayEquals(image, ImagePolicy.prepare(image, 1600))
        for (bytes in listOf(byteArrayOf(), "not an image".toByteArray(), image.take(24).toByteArray())) {
            assertFalse(ImagePolicy.accepts(bytes, 1600))
            try {
                ImagePolicy.prepare(bytes, 1600)
                fail("Invalid image must be rejected")
            } catch (_: InvalidImage) { }
        }
    }

    @Test fun postAndProfileUploadsAreResizedWithoutUpscaling() {
        val bitmap = Bitmap.createBitmap(2000, 1200, Bitmap.Config.ARGB_8888)
        val source = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, source)
        bitmap.recycle()
        for (edge in listOf(1600, 512)) {
            val encoded = ImagePolicy.prepare(source.toByteArray(), edge)
            assertTrue(ImagePolicy.accepts(encoded, edge))
            val decoded = checkNotNull(BitmapFactory.decodeByteArray(encoded, 0, encoded.size))
            assertEquals(edge, decoded.width)
            assertTrue(decoded.height <= edge)
            decoded.recycle()
        }
        // Receipt checks the original dimensions and never silently resizes signed data.
        assertFalse(ImagePolicy.accepts(source.toByteArray(), 1600))
    }

    @Test fun receivedImagesOverByteLimitAreRejected() {
        val oversized = image.copyOf(ImagePolicy.MAXIMUM_BYTES + 1)
        assertFalse(ImagePolicy.accepts(oversized, 1600))
    }
}
