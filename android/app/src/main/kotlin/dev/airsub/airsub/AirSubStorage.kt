package dev.airsub.airsub

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.math.roundToInt

class AirSubFileProvider : FileProvider()

internal class AirSubStorage(private val context: Context) {
    val data get() = File(context.filesDir, "airsub")
    val inbox get() = File(context.filesDir, "Documents/AirSub")
    private val staging get() = File(context.cacheDir, "airsub-picks")

    fun ensure(dir: File): File {
        if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) {
            throw IOException("无法创建应用目录")
        }
        return dir
    }

    fun readable(path: String, previewImport: Boolean = false): File {
        val file = File(path).canonicalFile
        val folder = file.parentFile
        val draft = previewImport && folder != null && folder.parentFile == staging.canonicalFile &&
            pickId.matches(folder.name)
        require(file.isFile && (draft || listOf(inbox, File(data, "outbox")).any {
            file.path.startsWith(it.canonicalPath + File.separator)
        })) { "文件已失效或不在应用的文件目录中" }
        return file
    }

    // The private viewer can play a single file from burn, but that directory
    // must never enter readable(), FileProvider or the export flow.
    fun videoFile(path: String): File {
        val file = File(path).canonicalFile
        require(file.extension.lowercase() in setOf("mp4", "mov", "m4v", "webm", "mkv")) {
            "不支持此视频格式"
        }
        if (file.parentFile != File(data.canonicalFile, "burn")) {
            return readable(file.path, previewImport = true)
        }
        require(file.isFile) { "视频已失效" }
        return file
    }

    // Decode a single sync frame on the activity's I/O worker. No surface,
    // playback, audio session or on-disk thumbnail is created for a draft.
    fun videoThumbnail(path: String, edge: Int): ByteArray? {
        val source = readable(path, previewImport = true)
        val limit = edge.coerceIn(1, 1280)
        val retriever = MediaMetadataRetriever()
        try {
            source.inputStream().use { retriever.setDataSource(it.fd) }
            val frame = if (Build.VERSION.SDK_INT >= 27) {
                // The requested box bounds both dimensions and preserves aspect ratio.
                retriever.getScaledFrameAtTime(500_000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, limit, limit)
            } else {
                retriever.getFrameAtTime(500_000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            } ?: return null
            try {
                val scale = limit.toDouble() / maxOf(frame.width, frame.height)
                val small = if (scale < 1) Bitmap.createScaledBitmap(
                    frame, (frame.width * scale).roundToInt().coerceAtLeast(1),
                    (frame.height * scale).roundToInt().coerceAtLeast(1), true
                ) else frame
                try {
                    val bytes = ByteArrayOutputStream()
                    return if (small.compress(Bitmap.CompressFormat.JPEG, 93, bytes)) bytes.toByteArray() else null
                } finally {
                    if (small !== frame) small.recycle()
                }
            } finally {
                frame.recycle()
            }
        } finally {
            retriever.release()
        }
    }

    fun importFiles(uris: List<Uri>, onlyMedia: Boolean = false): List<String> {
        val imported = mutableListOf<File>()
        try {
            for (uri in uris.distinct()) {
                require(uri.scheme == "content") { "仅支持系统文件选择器提供的内容" }
                val resolver = context.contentResolver
                val label = runCatching {
                    resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                        ?.use { c ->
                            val column = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                            if (column >= 0 && c.moveToFirst()) c.getString(column) else null
                        }
                }.getOrNull()
                val type = resolver.getType(uri)?.substringBefore(';')?.trim()?.lowercase()
                val fallback = MimeTypeMap.getSingleton()
                    .getExtensionFromMimeType(type)?.let { "文件.$it" } ?: "文件"
                val name = safeName(label?.takeIf { it.isNotBlank() } ?: fallback)
                val target = if (onlyMedia) {
                    val mediaType = type?.takeUnless { it == "application/octet-stream" } ?: mime(name)
                    require(mediaType.startsWith("image/") || mediaType.startsWith("video/")) {
                        "请选择图片或视频"
                    }
                    mediaName(name, mediaType)
                } else name
                val dir = ensure(File(staging, UUID.randomUUID().toString()))
                val output = File(dir, target)
                imported.add(output)
                val source = resolver.openInputStream(uri) ?: throw IOException("无法读取所选文件")
                source.use { input ->
                    output.outputStream().use { input.copyTo(it, 128 * 1024) }
                }
            }
            return imported.map { it.absolutePath }
        } catch (ex: Exception) {
            imported.forEach { file -> file.delete(); file.parentFile?.delete() }
            throw ex
        }
    }

    fun save(file: File, target: Uri) {
        require(target.scheme == "content") { "请选择有效的保存位置" }
        val output = context.contentResolver.openOutputStream(target, "wt")
            ?: throw IOException("无法写入所选位置")
        output.use { destination ->
            file.inputStream().use { it.copyTo(destination, 128 * 1024) }
        }
    }

    companion object {
        private val unsafe = Regex("""[\\/\p{Cntrl}]""")
        private val pickId = Regex("""[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}""")

        // Some picker providers return a display label without a usable suffix.
        // Flutter classifies local attachments by name. Keep matching suffixes,
        // including aliases such as .jpeg, and never transcode the selected data.
        private fun mediaName(name: String, type: String): String {
            val existing = mime(name)
            if (existing == type) return name
            val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(type) ?: return name
            val stem = if (existing.startsWith("image/") || existing.startsWith("video/")) {
                name.substringBeforeLast('.')
            } else name
            return safeName("$stem.$extension")
        }

        fun safeName(raw: String): String {
            val name = raw.replace(unsafe, "_").trim().ifEmpty { "文件" }
            if (name == "." || name == "..") return "文件"
            if (name.toByteArray().size <= 240) return name
            val suffix = name.substringAfterLast('.', "").takeIf { it.length in 1..16 }
            return name.take(54).trimEnd() + (suffix?.let { ".$it" } ?: "")
        }

        fun mime(name: String): String {
            val ext = name.substringAfterLast('.', "").lowercase()
            if (ext == "zip") return "application/zip"
            return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?: "application/octet-stream"
        }

        fun canPreview(file: File): Boolean =
            file.extension.lowercase() !in setOf("apk", "apks", "xapk", "apkm", "aab", "dex") &&
                mime(file.name) != "application/vnd.android.package-archive"
    }
}
