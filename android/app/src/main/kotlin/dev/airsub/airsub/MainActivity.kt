package dev.airsub.airsub

import android.app.Activity
import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.CameraManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.ext.SdkExtensions
import android.provider.MediaStore
import android.provider.Settings
import android.view.DragEvent
import android.view.View
import android.view.Surface
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val photoWorker = Executors.newSingleThreadExecutor()
    private val storage by lazy { AirSubStorage(applicationContext) }
    private val nearby by lazy { NearbyPublisher(applicationContext) }
    private var channel: MethodChannel? = null
    private var video: InlineVideoChannel? = null
    private var hostResumed = false
    private var tappedPeer: String? = null
    private var viewerAddedSecure = false
    private val tilt = TiltEvents()
    private var tiltChannel: EventChannel? = null
    private var permissionResult: MethodChannel.Result? = null
    private var pickerResult: MethodChannel.Result? = null
    private val installer = UpdateInstaller(this, worker) {
        hostResumed && pickerResult == null && permissionResult == null
    }
    private var pendingSave: File? = null
    private var mediaOnly = false
    private var multicastLock: WifiManager.MulticastLock? = null
    private val incomingFiles = mutableListOf<String>()
    private val incomingText = mutableListOf<String>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) acceptShare(intent)
        acceptNotification(intent)
        // Android split-screen / cross-app drops use the same staging area
        // as a system share. Hold the temporary grants until import finishes.
        findViewById<View>(android.R.id.content).setOnDragListener { _, event ->
            when (event.action) {
                DragEvent.ACTION_DRAG_STARTED -> event.clipDescription != null
                DragEvent.ACTION_DROP -> {
                    val clips = event.clipData ?: return@setOnDragListener false
                    val uris = (0 until clips.itemCount)
                        .mapNotNull { clips.getItemAt(it).uri }.filter { it.scheme == "content" }
                    if (uris.isEmpty()) return@setOnDragListener false
                    val permission = runCatching { requestDragAndDropPermissions(event) }.getOrNull()
                    importShare(uris, null) { permission?.release() }
                    true
                }
                else -> true
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        acceptShare(intent)
        acceptNotification(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        video = InlineVideoChannel(flutterEngine, storage) { hostResumed }
        tiltChannel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "airsub/tilt")
        tiltChannel?.setStreamHandler(tilt)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "airsub/platform")
        channel?.setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (error: Exception) {
                result.error("android", error.message ?: "操作失败", null)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        hostResumed = true
        installer.onResume()
        tilt.updateSampling()
    }

    override fun onPause() {
        hostResumed = false
        video?.pauseAll()
        tilt.updateSampling()
        super.onPause()
    }

    /** Screen-relative gravity, with +x right and +y down. No samples are persisted. */
    private inner class TiltEvents : EventChannel.StreamHandler, SensorEventListener {
        private val manager by lazy { getSystemService(Context.SENSOR_SERVICE) as? SensorManager }
        private var sink: EventChannel.EventSink? = null
        private var sensor: Sensor? = null
        private var lastTime = 0L
        private var x = 0.0
        private var y = 0.0

        override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
            sink = events
            updateSampling()
        }

        override fun onCancel(arguments: Any?) {
            sink = null
            updateSampling()
        }

        fun updateSampling() {
            if (!hostResumed || sink == null) {
                if (sensor != null) manager?.unregisterListener(this)
                sensor = null
                lastTime = 0L
                x = 0.0
                y = 0.0
                return
            }
            if (sensor != null) return
            for (type in intArrayOf(Sensor.TYPE_GRAVITY, Sensor.TYPE_ACCELEROMETER)) {
                val candidate = manager?.getDefaultSensor(type) ?: continue
                if (runCatching { manager?.registerListener(this, candidate, 40_000) }.getOrNull() == true) {
                    sensor = candidate
                    return
                }
            }
            sink?.success(listOf(0.0, 0.0))
        }

        override fun onSensorChanged(event: SensorEvent) {
            if (event.sensor != sensor || !hostResumed || sink == null) return
            if (lastTime != 0L && event.timestamp - lastTime < 33_000_000L) return
            val gx = event.values[0].toDouble() / SensorManager.GRAVITY_EARTH
            val gy = event.values[1].toDouble() / SensorManager.GRAVITY_EARTH
            if (!gx.isFinite() || !gy.isFinite()) return
            val weight = if (lastTime == 0L || event.sensor.type == Sensor.TYPE_GRAVITY) 1.0 else 0.18
            x += (gx - x) * weight
            y += (gy - y) * weight
            lastTime = event.timestamp
            val (dx, dy) = when (window.decorView.display?.rotation) {
                Surface.ROTATION_90 -> y to x
                Surface.ROTATION_180 -> x to -y
                Surface.ROTATION_270 -> -y to -x
                else -> -x to y
            }
            sink?.success(listOf(dx.coerceIn(-1.0, 1.0), dy.coerceIn(-1.0, 1.0)))
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "deviceName" -> result.success(deviceName())
            "lanInterfaces" -> io(result) { lanInterfaces(applicationContext) }
            "scanPairingCode" -> {
                if (permissionResult != null) {
                    result.error("busy", "请先完成权限确认", null)
                } else {
                    launchPicker(Intent(this, PairingScannerActivity::class.java), SCAN, result)
                }
            }
            "isForeground" -> result.success(
                hostResumed && hasWindowFocus() && !isFinishing && !isDestroyed &&
                    pickerResult == null && permissionResult == null && !installer.busy
            )
            "secureViewer" -> result.success(setSecureViewer(call.argument<Boolean>("enabled") == true))
            "protectDataKey", "unprotectDataKey" -> {
                val input = requireNotNull(call.arguments as? ByteArray)
                val wrap = call.method == "protectDataKey"
                io(result, { DeviceKey.apply(input, wrap) }) { output ->
                    try {
                        result.success(output)
                    } finally {
                        if (!wrap) output.fill(0)
                    }
                }
            }
            "dataDir" -> io(result) { storage.ensure(storage.data).absolutePath }
            "downloads" -> io(result) { storage.ensure(storage.inbox).absolutePath }
            "updateCacheDir" -> io(result) { installer.directory.absolutePath }
            "installUpdate" -> installer.install(call.argument("path"), call.argument("sha256"), result)
            "openUpdateUrl" -> result.success(installer.openRelease(call.argument("url")))
            "permissionStatus" -> io(result) { permissionStatus() }
            "requestCameraPermission" -> request(android.Manifest.permission.CAMERA, result)
            "requestPermission" -> {
                if (Build.VERSION.SDK_INT >= 33) request(POST, result)
                else result.success(notificationsAllowed())
            }
            "requestNetworkPermission" -> {
                if (Build.VERSION.SDK_INT >= 37) request(LOCAL_NETWORK, result)
                else result.success(true)
            }
            "networkAllowed" -> result.success(networkAllowed())
            "appPermissions" -> {
                try {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                    result.success(true)
                } catch (_: ActivityNotFoundException) {
                    result.success(false)
                }
            }
            "moveToBackground" -> result.success(moveTaskToBack(true))
            "setResident" -> result.success(ConnectionNotice.update(
                this, hostResumed, call.argument<String>("peer"), call.argument<Boolean>("online") == true, channel
            ))
            "notificationSettings" -> {
                val request = if (Build.VERSION.SDK_INT >= 26) {
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                } else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                result.success(runCatching { startActivity(request) }.isSuccess)
            }
            "transferProgress" -> {
                val id = call.argument<String>("id")
                if (id == null) {
                    TransferNotice.clear()
                } else {
                    val progress = call.argument<Int>("percent")?.let {
                        TransferNotice.Progress(
                            call.argument<String>("peer").orEmpty(),
                            call.argument<String>("title").orEmpty(),
                            call.argument<String>("detail").orEmpty(),
                            it.coerceIn(0, 100)
                        )
                    }
                    TransferNotice.update(this, hostResumed, id, progress)
                }
                result.success(null)
            }
            "notify" -> {
                notifyMessage(call)
                result.success(null)
            }
            "takeNotification" -> {
                result.success(tappedPeer)
                tappedPeer = null
            }
            "dismissNotification" -> {
                val key = call.argument<String>("peer")
                if (!key.isNullOrEmpty()) getSystemService(NotificationManager::class.java).cancel(key, MESSAGE_ID)
                result.success(null)
            }
            "dismissAllNotifications" -> {
                TransferNotice.clear()
                getSystemService(NotificationManager::class.java).cancelAll()
                result.success(null)
            }
            "nearbyServices" -> {
                val port = call.argument<Int>("port") ?: 0
                val enabled = port in 1..65535 && networkAllowed()
                nearby.update(if (enabled) port else 0)
                // Only hold the Wi-Fi receive lock while discovering peers.
                runCatching { setMulticast(enabled) }
                result.success(emptyList<String>())
            }
            "photoPreview" -> {
                val path = requireNotNull(call.argument<String>("path"))
                val edge = requireNotNull(call.argument<Int>("edge"))
                photoWorker.execute {
                    val preview = runCatching {
                        PhotoPreview.decode(storage.readable(path, previewImport = true), edge)
                    }.getOrNull()
                    runOnUiThread { if (!isDestroyed) result.success(preview) }
                }
            }
            "videoThumbnail" -> {
                val path = requireNotNull(call.argument<String>("path"))
                val edge = call.argument<Int>("edge") ?: 384
                io(result) { storage.videoThumbnail(path, edge) }
            }
            "pickFiles" -> {
                val images = call.argument<Boolean>("images") == true
                val media = call.argument<Boolean>("media") == true
                if (media && launchMediaPicker(result)) return
                val picker = Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(if (images && !media) "image/*" else "*/*")
                    .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                if (media) {
                    picker.putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
                }
                launchPicker(picker, PICK, result, onlyMedia = media)
            }
            "saveChatMedia", "readChatQr" -> {
                val path = requireNotNull(call.argument<String>("path"))
                io(result) {
                    val source = storage.readable(path)
                    if (call.method == "saveChatMedia") ChatMedia.save(this, source)
                    else ChatMedia.qrCode(source)
                }
            }
            "shareChatMedia" -> {
                val path = requireNotNull(call.argument<String>("path"))
                io(result, { storage.readable(path) }) { file ->
                    ChatMedia.share(this, file)
                    result.success(true)
                }
            }
            "openFile", "saveAs" -> {
                val path = requireNotNull(call.argument<String>("path"))
                io(result, { storage.readable(path) }) { file ->
                    if (call.method == "openFile") {
                        result.success(openFile(file))
                    } else {
                        val name = AirSubStorage.safeName(call.argument<String>("name") ?: file.name)
                        val picker = Intent(Intent.ACTION_CREATE_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                            .setType(AirSubStorage.mime(name))
                            .putExtra(Intent.EXTRA_TITLE, name)
                        launchPicker(picker, SAVE, result, file)
                    }
                }
            }
            // The inbox is app-private. Export selected files with ACTION_CREATE_DOCUMENT.
            "openFolder" -> result.success(false)
            "takeShared" -> {
                result.success(incomingFiles.toList())
                incomingFiles.clear()
            }
            "takeText" -> {
                result.success(incomingText.joinToString("\n").ifEmpty { null })
                incomingText.clear()
            }
            else -> result.notImplemented()
        }
    }

    private fun deviceName(): String {
        val name = if (Build.VERSION.SDK_INT >= 25) {
            runCatching {
                Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
            }.getOrNull()
        } else null
        return name?.trim()?.takeIf { it.isNotEmpty() } ?: Build.MODEL.orEmpty().trim()
    }

    private fun setSecureViewer(enabled: Boolean): Boolean {
        val flag = WindowManager.LayoutParams.FLAG_SECURE
        val wasSecure = (window.attributes.flags and flag) != 0
        if (enabled && !wasSecure) {
            window.addFlags(flag)
            viewerAddedSecure = true
        } else if (!enabled && viewerAddedSecure) {
            // Do not remove protection that predated this viewer.
            window.clearFlags(flag)
            viewerAddedSecure = false
        } else return true
        return ((window.attributes.flags and flag) != 0) == enabled
    }

    private fun networkAllowed(): Boolean =
        Build.VERSION.SDK_INT < 37 || checkSelfPermission(LOCAL_NETWORK) == PackageManager.PERMISSION_GRANTED

    private fun notificationsAllowed(): Boolean =
        (Build.VERSION.SDK_INT < 33 || checkSelfPermission(POST) == PackageManager.PERMISSION_GRANTED) &&
            getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    // Some system images declare a camera even when no camera is attached.
    // Read the same public device list that the QR scanner uses, without opening it.
    private fun hasCamera(): Boolean = try {
        getSystemService(CameraManager::class.java).cameraIdList.isNotEmpty()
    } catch (_: Exception) {
        packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
    }

    // Read-only. Only an explicit tap can open a runtime permission dialog.
    private fun permissionStatus(): Map<String, Boolean> = mapOf(
        "networkRuntime" to (Build.VERSION.SDK_INT >= 37),
        "network" to networkAllowed(),
        "cameraAvailable" to hasCamera(),
        "camera" to (checkSelfPermission(android.Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED),
        "notificationRuntime" to (Build.VERSION.SDK_INT >= 33),
        "notifications" to notificationsAllowed(),
        "backgroundRestricted" to (Build.VERSION.SDK_INT >= 28 &&
            getSystemService(ActivityManager::class.java).isBackgroundRestricted),
        "batteryExempt" to getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)
    )

    private fun request(permission: String, result: MethodChannel.Result) {
        if (checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
        } else if (permissionResult != null || installer.busy) {
            result.error("busy", "正在请求另一项权限", null)
        } else {
            permissionResult = result
            try {
                requestPermissions(arrayOf(permission), PERMISSION)
            } catch (_: RuntimeException) {
                permissionResult = null
                result.success(false)
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        if (requestCode == PERMISSION) {
            val result = permissionResult
            permissionResult = null
            result?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        } else {
            super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        }
    }

    private fun acceptNotification(intent: Intent) {
        if (intent.action != OPEN_CHAT || !intent.hasExtra("peer")) return
        tappedPeer = intent.getStringExtra("peer")?.take(128) ?: return
        intent.removeExtra("peer")
        channel?.invokeMethod("notificationReady", null)
    }

    @Suppress("DEPRECATION")
    private fun notifyMessage(call: MethodCall) {
        val title = call.argument<String>("title") ?: "同频"
        val body = call.argument<String>("body").orEmpty()
        val peer = call.argument<String>("peer").orEmpty()
        val count = call.argument<Int>("count") ?: 1
        val quiet = call.argument<Boolean>("quiet") == true
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(POST) != PackageManager.PERMISSION_GRANTED) return
        val manager = getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(
                NotificationChannel(MESSAGES, "消息与文件", NotificationManager.IMPORTANCE_DEFAULT)
            )
        }
        fun builder() = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(this, MESSAGES)
        } else Notification.Builder(this)
        val launch = Intent(this, MainActivity::class.java)
            .setAction(OPEN_CHAT)
            .putExtra("peer", peer)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val tap = PendingIntent.getActivity(
            this, peer.hashCode(), launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val locked = builder()
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle("同频").setContentText(if (peer.isEmpty()) "设备配对请求" else "收到新消息")
            .build()
        val notice = builder()
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setContentTitle(title.take(120)).setContentText(body.take(512))
            .setContentIntent(tap).setAutoCancel(true)
            .setNumber(count).setOnlyAlertOnce(quiet)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setPublicVersion(locked)
        if (Build.VERSION.SDK_INT < 26 && !quiet) {
            notice.setDefaults(Notification.DEFAULT_ALL)
        }
        manager.notify(peer.ifEmpty { null }, MESSAGE_ID, notice.build())
    }

    private fun setMulticast(enable: Boolean) {
        if (!enable) {
            multicastLock?.let { if (it.isHeld) it.release() }
            multicastLock = null
        } else if (multicastLock == null) {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
            multicastLock = wifi.createMulticastLock("AirSub:discovery").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    private fun openFile(file: File): Boolean {
        if (!AirSubStorage.canPreview(file)) return false
        val uri = FileProvider.getUriForFile(this, "$packageName.files", file)
        return view(uri, AirSubStorage.mime(file.name))
    }

    private fun view(uri: Uri, mime: String): Boolean {
        val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        return try {
            startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    // The system picker grants read access to selected items only. Some Android
    // 11–12 devices also have it through a Google Play system update.
    private fun launchMediaPicker(result: MethodChannel.Result): Boolean {
        if (Build.VERSION.SDK_INT < 30) return false
        if (Build.VERSION.SDK_INT < 33 && SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) < 2) {
            return false
        }
        val limit = MediaStore.getPickImagesMaxLimit()
        if (limit < 2) return false
        val picker = Intent(MediaStore.ACTION_PICK_IMAGES)
            .putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, limit)
        if (Build.VERSION.SDK_INT >= 35 || SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 12) {
            picker.putExtra(MediaStore.EXTRA_PICK_IMAGES_IN_ORDER, true)
        }
        return try {
            launchPicker(picker, PICK, result, onlyMedia = true)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    private fun launchPicker(
        picker: Intent, code: Int, result: MethodChannel.Result, file: File? = null,
        onlyMedia: Boolean = false
    ) {
        if (pickerResult != null || installer.busy) {
            result.error("busy", "请先完成当前操作", null)
            return
        }
        startActivityForResult(picker, code)
        pickerResult = result
        pendingSave = file
        mediaOnly = onlyMedia
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK && requestCode != SAVE && requestCode != SCAN) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = pickerResult ?: return
        val source = pendingSave
        val onlyMedia = mediaOnly
        pickerResult = null
        pendingSave = null
        mediaOnly = false
        if (requestCode == SCAN) {
            when (resultCode) {
                Activity.RESULT_OK -> result.success(data?.getStringExtra(PairingScannerActivity.CODE))
                Activity.RESULT_CANCELED -> result.success(null)
                else -> result.error(
                    "camera", data?.getStringExtra(PairingScannerActivity.ERROR) ?: "相机不可用", null
                )
            }
            return
        }
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(if (requestCode == PICK) emptyList<String>() else false)
            return
        }
        if (requestCode == PICK) {
            val uris = collectUris(data)
            io(result) { storage.importFiles(uris, onlyMedia) }
        } else {
            val target = data.data
            if (source == null || target == null) result.success(false)
            else io(result) {
                storage.save(source, target)
                true
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun collectUris(intent: Intent): List<Uri> {
        val uris = linkedSetOf<Uri>()
        intent.clipData?.let { clips ->
            for (i in 0 until clips.itemCount) clips.getItemAt(i).uri?.let(uris::add)
        }
        when (intent.action) {
            Intent.ACTION_SEND -> intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let(uris::add)
            Intent.ACTION_SEND_MULTIPLE ->
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let(uris::addAll)
            else -> intent.data?.let(uris::add)
        }
        return uris.filter { it.scheme == "content" }
    }

    private fun acceptShare(intent: Intent) {
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        val text = runCatching { intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString() }.getOrNull()
        val uris = runCatching { collectUris(intent) }.getOrDefault(emptyList())
        if (text.isNullOrBlank() && uris.isEmpty()) return
        importShare(uris, text)
    }

    private fun importShare(uris: List<Uri>, text: String?, release: () -> Unit = {}) {
        worker.execute {
            val files = runCatching { storage.importFiles(uris) }
            runOnUiThread {
                release()
                if (!isDestroyed) {
                    if (!text.isNullOrBlank()) incomingText.add(text)
                    incomingFiles.addAll(files.getOrDefault(emptyList()))
                    if (files.isFailure) {
                        channel?.invokeMethod("shareFailed", "无法读取分享的文件，请重新选择")
                    }
                    channel?.invokeMethod("sharedReady", null)
                }
            }
        }
    }

    private fun <T> io(result: MethodChannel.Result, job: () -> T) {
        io(result, job) { result.success(it) }
    }

    private fun <T> io(result: MethodChannel.Result, job: () -> T, complete: (T) -> Unit) {
        worker.execute {
            val outcome = runCatching(job)
            runOnUiThread {
                if (!isDestroyed) {
                    try {
                        complete(outcome.getOrThrow())
                    } catch (ex: Exception) {
                        result.error("file", ex.message ?: "文件操作失败", null)
                    }
                }
            }
        }
    }

    override fun onDestroy() {
        installer.close()
        nearby.update(0)
        ConnectionNotice.clear()
        TransferNotice.clear()
        video?.close()
        video = null
        if (viewerAddedSecure) setSecureViewer(false)
        tilt.onCancel(null)
        tiltChannel?.setStreamHandler(null)
        tiltChannel = null
        setMulticast(false)
        channel?.setMethodCallHandler(null)
        channel = null
        worker.shutdown()
        photoWorker.shutdownNow()
        super.onDestroy()
    }

    companion object {
        private const val POST = "android.permission.POST_NOTIFICATIONS"
        private const val LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"
        private const val PERMISSION = 4190
        private const val PICK = 4191
        private const val SAVE = 4192
        private const val SCAN = 4193
        const val OPEN_CHAT = "dev.airsub.airsub.OPEN_CHAT"
        private const val MESSAGES = "airsub.messages"
        private const val MESSAGE_ID = 100
    }
}
