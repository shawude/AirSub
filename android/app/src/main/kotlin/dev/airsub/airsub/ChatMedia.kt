package dev.airsub.airsub

import android.app.Activity
import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.io.File
import java.io.IOException

// Callers pass only files resolved by AirSubStorage.readable without draft or burn access.
internal object ChatMedia {
    fun share(activity: Activity, source: File) {
        val uri = FileProvider.getUriForFile(activity, activity.packageName + ".files", source)
        val send = Intent(Intent.ACTION_SEND)
            .setType(AirSubStorage.mime(source.name))
            .putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        send.clipData = ClipData.newUri(activity.contentResolver, source.name, uri)
        activity.startActivity(Intent.createChooser(send, "更多打开方式"))
    }

    fun save(activity: Activity, source: File): Boolean {
        if (Build.VERSION.SDK_INT < 29) return false
        val type = AirSubStorage.mime(source.name)
        val video = type.startsWith("video/")
        if (!video && !type.startsWith("image/")) return false
        val collection = if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val directory = if (video) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, source.name)
            put(MediaStore.MediaColumns.MIME_TYPE, type)
            put(MediaStore.MediaColumns.RELATIVE_PATH, directory + "/AirSub")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val resolver = activity.contentResolver
        val uri = resolver.insert(collection, values) ?: throw IOException("无法创建相册项目")
        try {
            val output = resolver.openOutputStream(uri) ?: throw IOException("无法保存文件")
            output.use { sink -> source.inputStream().use { it.copyTo(sink, 128 * 1024) } }
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            if (resolver.update(uri, values, null, null) != 1) throw IOException("无法完成保存")
            return true
        } catch (error: Exception) {
            runCatching { resolver.delete(uri, null, null) }
            throw error
        }
    }

    fun qrCode(file: File): String? {
        val options = BitmapFactory.Options().apply {
            inJustDecodeBounds = true
            inSampleSize = 1
        }
        BitmapFactory.decodeFile(file.path, options)
        if (options.outWidth < 1 || options.outHeight < 1 ||
            options.outWidth.toLong() * options.outHeight > 120_000_000) return null
        while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize > 2048) {
            options.inSampleSize *= 2
        }
        options.inJustDecodeBounds = false
        val image = BitmapFactory.decodeFile(file.path, options) ?: return null
        try {
            val w = image.width
            val h = image.height
            val pixels = IntArray(w * h)
            image.getPixels(pixels, 0, w, 0, 0, w, h)
            val source = RGBLuminanceSource(w, h, pixels)
            for (frame in listOf(source, source.invert())) {
                try {
                    val code = QRCodeReader().decode(
                        BinaryBitmap(HybridBinarizer(frame)),
                        mapOf(DecodeHintType.TRY_HARDER to true)
                    )
                    if (code.text.isNotBlank()) return code.text
                } catch (_: ReaderException) {
                    // Retry light codes on dark backgrounds.
                }
            }
            return null
        } finally {
            image.recycle()
        }
    }
}
