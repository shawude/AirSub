package dev.airsub.airsub

import android.graphics.Bitmap
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.os.Build
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.roundToInt

/** SDR display copies only. The shared/imported file is never rewritten. */
internal object PhotoPreview {
    fun decode(source: File, edge: Int): ByteArray? {
        if (Build.VERSION.SDK_INT < 28) return null
        require(edge in 1..3000)
        // ImageDecoder applies the camera's EXIF/HEIF transform. Request a
        // software sRGB surface before the image reaches the Flutter renderer.
        val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(source)) { decoder, info, _ ->
            val width = info.size.width
            val height = info.size.height
            require(width > 0 && height > 0 && width.toLong() * height <= 120_000_000)
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            val ratio = edge.toDouble() / maxOf(width, height)
            if (ratio < 1) {
                decoder.setTargetSize(
                    (width * ratio).roundToInt().coerceAtLeast(1),
                    (height * ratio).roundToInt().coerceAtLeast(1)
                )
            }
        }
        try {
            // Android 14+ can otherwise re-embed the original HDR gain map
            // even after resizing. Draw into an ordinary 8-bit sRGB bitmap.
            if (Build.VERSION.SDK_INT >= 34) bitmap.gainmap = null
            val plain = if (bitmap.config == Bitmap.Config.ARGB_8888 && bitmap.colorSpace?.isSrgb == true) {
                bitmap
            } else {
                Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888).also {
                    android.graphics.Canvas(it).drawBitmap(bitmap, 0f, 0f, null)
                    it.setHasAlpha(bitmap.hasAlpha())
                }
            }
            try {
                val output = ByteArrayOutputStream()
                val format = if (plain.hasAlpha()) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
                return if (plain.compress(format, 97, output)) output.toByteArray() else null
            } finally {
                if (plain !== bitmap) plain.recycle()
            }
        } finally {
            bitmap.recycle()
        }
    }
}
