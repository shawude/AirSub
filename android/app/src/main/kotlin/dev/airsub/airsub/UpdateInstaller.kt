package dev.airsub.airsub

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executor

/** The only APK handoff. Ordinary chat attachments cannot enter this path. */
internal class UpdateInstaller(
    private val activity: Activity,
    private val worker: Executor,
    private val foreground: () -> Boolean
) {
    private class Request(val apk: File, val digest: String, val result: MethodChannel.Result)
    private var pending: Request? = null
    private var awaitingPermission = false
    val busy get() = pending != null
    val directory: File get() {
        val root = File(activity.cacheDir.canonicalFile, "airsub-updates")
        require(root == root.canonicalFile) { "更新目录不可用" }
        return root
    }

    fun openRelease(url: String?): Boolean {
        if (busy || !foreground() || url == null || !RELEASE_URL.matches(url)) return false
        return try {
            activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))
            true
        } catch (_: RuntimeException) {
            false
        }
    }

    fun install(path: String?, sha256: String?, result: MethodChannel.Result) {
        if (busy || !foreground()) {
            result.error("busy", "请回到同频并完成当前操作", null)
            return
        }
        if (path.isNullOrBlank() || sha256 == null || !DIGEST.matches(sha256)) {
            result.error("update_invalid", "更新包校验失败", null)
            return
        }
        val request = Request(File(path), sha256, result)
        pending = request
        verify(request, mayAsk = true)
    }

    fun onResume() {
        val request = pending ?: return
        if (!awaitingPermission) return
        awaitingPermission = false
        // A trip to Settings does not imply approval. Recheck the file as
        // well as the grant before handing its read-only URI to Android.
        verify(request, mayAsk = false)
    }

    fun close() {
        awaitingPermission = false
        fail("update_unavailable", "安装已取消")
    }

    private fun fail(code: String, message: String) {
        val request = pending ?: return
        pending = null
        request.result.error(code, message, null)
    }

    private fun verify(request: Request, mayAsk: Boolean) {
        worker.execute {
            val error = try {
                validate(request)
            } catch (_: Exception) {
                "update_invalid"
            }
            activity.runOnUiThread {
                if (pending !== request) return@runOnUiThread
                when {
                    error == "update_signature" -> fail(error, "更新包与当前应用的签名不一致")
                    error == "update_version" -> fail(error, "安装包的构建号没有提高")
                    error != null -> fail(error, "更新包无效，请重新下载")
                    !foreground() || activity.isFinishing || activity.isDestroyed ->
                        fail("busy", "请回到同频后重试")
                    else -> prompt(request, mayAsk)
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun validate(request: Request): String? {
        val apk = request.apk
        if (apk != apk.canonicalFile || apk.parentFile?.parentFile != directory ||
            !apk.isFile || !APK_NAME.matches(apk.name)) return "update_invalid"
        val hash = MessageDigest.getInstance("SHA-256")
        apk.inputStream().use { input ->
            val buffer = ByteArray(128 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                hash.update(buffer, 0, count)
            }
        }
        val expected = request.digest.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        if (!MessageDigest.isEqual(hash.digest(), expected)) return "update_invalid"

        val manager = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
            else PackageManager.GET_SIGNATURES
        val next = manager.getPackageArchiveInfo(apk.path, flags) ?: return "update_invalid"
        if (next.packageName != activity.packageName) return "update_invalid"
        val current = manager.getPackageInfo(activity.packageName, flags)
        fun PackageInfo.signers() = if (Build.VERSION.SDK_INT >= 28)
            signingInfo?.apkContentsSigners?.toSet() else signatures?.toSet()
        val signers = current.signers()
        if (signers.isNullOrEmpty() || signers != next.signers()) return "update_signature"
        fun PackageInfo.buildNumber() = if (Build.VERSION.SDK_INT >= 28)
            longVersionCode else versionCode.toLong()
        if (next.buildNumber() <= current.buildNumber()) return "update_version"
        return null
    }

    @Suppress("DEPRECATION")
    private fun prompt(request: Request, mayAsk: Boolean) {
        try {
            val manager = activity.packageManager
            if (Build.VERSION.SDK_INT >= 26 && !manager.canRequestPackageInstalls()) {
                if (!mayAsk) {
                    fail("update_permission", "未允许同频安装应用")
                    return
                }
                val source = Uri.fromParts("package", activity.packageName, null)
                activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, source))
                awaitingPermission = true
                return
            }
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", request.apk)
            val intent = Intent(Intent.ACTION_INSTALL_PACKAGE)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            val flags = PackageManager.MATCH_DEFAULT_ONLY or PackageManager.MATCH_SYSTEM_ONLY
            val installer = manager.queryIntentActivities(intent, flags).firstOrNull()?.activityInfo
            if (installer == null) {
                fail("update_unavailable", "找不到系统安装程序")
                return
            }
            activity.startActivity(intent.setClassName(installer.packageName, installer.name))
        } catch (_: Exception) {
            fail("update_unavailable", "无法打开系统安装程序，请检查安装权限")
            return
        }
        pending = null
        request.result.success(true)
    }

    companion object {
        private const val VERSION = """[0-9]{1,10}\.[0-9]{1,10}\.[0-9]{1,10}"""
        private val RELEASE_URL = Regex("""https://github\.com/shawude/AirSub/releases/(?:latest|tag/v?$VERSION)""")
        private val DIGEST = Regex("[a-fA-F0-9]{64}")
        private val APK_NAME = Regex("""AirSub-v$VERSION-android-(?:arm64-v8a|armeabi-v7a|x86_64|all)(?:-test)?\.apk""")
    }
}
