package dev.airsub.airsub

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.nio.ByteBuffer

/** Single worker, Y plane only. The QR finder patterns work in any rotation. */
internal class PairingQrDecoder {
    private val reader = QRCodeReader()
    private val hints = mapOf(DecodeHintType.TRY_HARDER to true)
    private var pixels = ByteArray(0)

    fun decode(y: ByteBuffer, width: Int, height: Int, rowStride: Int, side: Int): String? {
        if (side !in 1..minOf(width, height) || rowStride < width) return null
        val left = (width - side) / 2
        val top = (height - side) / 2
        val first = y.position() + top * rowStride + left
        if (first + (side - 1) * rowStride + side > y.limit()) return null
        if (pixels.size != side * side) pixels = ByteArray(side * side)
        val plane = y.duplicate()
        for (row in 0 until side) {
            plane.position(first + row * rowStride)
            plane.get(pixels, row * side, side)
        }
        val source = PlanarYUVLuminanceSource(pixels, side, side, 0, 0, side, side, false)
        return read(source) ?: read(source.invert())
    }

    private fun read(source: LuminanceSource): String? = try {
        reader.decode(BinaryBitmap(HybridBinarizer(source)), hints).text
    } catch (_: ReaderException) {
        null
    } finally {
        reader.reset()
    }
}
