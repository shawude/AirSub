package dev.airsub.airsub

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.ImageReader
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Size
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.Button
import android.widget.FrameLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.roundToInt

/** Non-exported scanner. Frames never leave this activity. Dart validates the resulting payload. */
class PairingScannerActivity : Activity(), TextureView.SurfaceTextureListener {
    private lateinit var preview: TextureView
    private val decoderThread = HandlerThread("AirSub QR")
    private lateinit var decoderHandler: Handler
    private var camera: CameraDevice? = null
    private var capture: CameraCaptureSession? = null
    private var reader: ImageReader? = null
    private var surface: Surface? = null
    private var active = false
    private var generation = 0
    private var requested = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setResult(RESULT_CANCELED)
        decoderThread.start()
        decoderHandler = Handler(decoderThread.looper)
        preview = TextureView(this).apply { surfaceTextureListener = this@PairingScannerActivity }
        val frame = FrameLayout(this).apply {
            fitsSystemWindows = true
            keepScreenOn = true
            setBackgroundColor(Color.BLACK)
            addView(preview)
            addView(ScanGuide(context))
            addView(TextView(context).apply {
                text = "扫描配对码"
                textSize = 18f
                gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
            }, FrameLayout.LayoutParams(-1, dp(60), Gravity.TOP))
            addView(Button(context, null, android.R.attr.borderlessButtonStyle).apply {
                text = "取消"
                textSize = 16f
                setTextColor(Color.WHITE)
                setOnClickListener { finish() }
            }, FrameLayout.LayoutParams(dp(80), dp(60), Gravity.TOP or Gravity.START))
        }
        setContentView(frame)
    }

    override fun onResume() {
        super.onResume()
        active = true
        if (hasCameraPermission()) {
            requested = false
            startIfReady()
        } else if (!requested) {
            requested = true
            requestPermissions(arrayOf(Manifest.permission.CAMERA), CAMERA_PERMISSION)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != CAMERA_PERMISSION) return
        if (hasCameraPermission()) {
            requested = false
            startIfReady()
        } else fail("未获得相机权限，请在系统设置中允许同频使用相机")
    }

    private fun hasCameraPermission() =
        checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun fail(message: String) {
        if (isFinishing || isDestroyed) return
        setResult(RESULT_FIRST_USER, Intent().putExtra(ERROR, message))
        finish()
    }

    @SuppressLint("MissingPermission")
    private fun startIfReady() {
        val texture = preview.surfaceTexture ?: return
        if (!active || isFinishing || surface != null || !hasCameraPermission() ||
            preview.width == 0 || preview.height == 0) return
        val token = ++generation
        try {
            val manager = getSystemService(CameraManager::class.java) ?: return fail("未找到相机")
            val id = manager.cameraIdList.firstOrNull {
                manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_BACK
            } ?: manager.cameraIdList.firstOrNull() ?: return fail("未找到相机")
            val info = manager.getCameraCharacteristics(id)
            val map = info.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?: return fail("相机不支持扫码")
            val yuv = map.getOutputSizes(ImageFormat.YUV_420_888)?.toSet().orEmpty()
            val sizes = map.getOutputSizes(SurfaceTexture::class.java).orEmpty().filter { it in yuv }
            val size = sizes.filter { it.width <= 1280 && it.height <= 960 }
                .minByOrNull { abs(it.width - 1280) + abs(it.height - 720) }
                ?: sizes.minByOrNull { it.width * it.height } ?: return fail("相机不支持扫码")
            texture.setDefaultBufferSize(size.width, size.height)
            val side = scalePreview(size, info.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 0)
            surface = Surface(texture)
            reader = createReader(token, size, side)
            val modes = info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES)
            val focus = listOf(
                CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE,
                CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO
            ).firstOrNull { modes?.contains(it) == true }
            manager.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(device: CameraDevice) {
                    if (generation != token || !active || isFinishing) return device.close()
                    camera = device
                    startPreview(token, device, focus)
                }

                override fun onDisconnected(device: CameraDevice) {
                    device.close()
                    if (generation == token) fail("相机已断开，请重新扫码")
                }

                override fun onError(device: CameraDevice, error: Int) {
                    device.close()
                    if (generation == token) fail("相机不可用，请关闭其他使用相机的应用后重试")
                }
            }, null)
        } catch (_: Exception) {
            fail("无法打开相机，请检查相机权限或稍后重试")
        }
    }

    // TextureView already accounts for sensor orientation. Center-crop without stretching.
    private fun scalePreview(size: Size, orientation: Int): Int {
        val w = preview.width.toFloat()
        val h = preview.height.toFloat()
        val rotation = (preview.display?.rotation ?: Surface.ROTATION_0) * 90
        val swap = (orientation - rotation) % 180 != 0
        val sw = if (swap) size.height else size.width
        val sh = if (swap) size.width else size.height
        val scale = maxOf(w / sw, h / sh)
        val quarter = rotation % 180 != 0
        preview.setTransform(Matrix().apply {
            val sx = scale * (if (quarter) sh else sw) / w
            val sy = scale * (if (quarter) sw else sh) / h
            setScale(sx, sy, w / 2, h / 2)
            postRotate(-rotation.toFloat(), w / 2, h / 2)
        })
        return (minOf(w, h) / scale * 0.94f).roundToInt()
    }

    private fun createReader(token: Int, size: Size, side: Int): ImageReader {
        val frames = ImageReader.newInstance(size.width, size.height, ImageFormat.YUV_420_888, 3)
        val decoder = PairingQrDecoder()
        var last = 0L
        frames.setOnImageAvailableListener({ source ->
            val frame = try {
                source.acquireLatestImage()
            } catch (_: IllegalStateException) {
                // A queued callback may race with releasing a paused preview.
                null
            } ?: return@setOnImageAvailableListener
            frame.use {
                val now = SystemClock.elapsedRealtime()
                if (now - last < 110L) return@setOnImageAvailableListener
                last = now
                val y = frame.planes[0]
                val code = decoder.decode(y.buffer, frame.width, frame.height, y.rowStride, side)
                    ?: return@setOnImageAvailableListener
                runOnUiThread {
                    if (generation == token && active && !isFinishing) {
                        setResult(RESULT_OK, Intent().putExtra(CODE, code))
                        finish()
                    }
                }
            }
        }, decoderHandler)
        return frames
    }

    @Suppress("DEPRECATION") // Handler-based capture sessions support API 24.
    private fun startPreview(token: Int, device: CameraDevice, focus: Int?) {
        try {
            val outputs = listOf(requireNotNull(surface), requireNotNull(reader).surface)
            val request = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                outputs.forEach(::addTarget)
                if (focus != null) set(CaptureRequest.CONTROL_AF_MODE, focus)
            }.build()
            device.createCaptureSession(outputs, object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(session: CameraCaptureSession) {
                    if (generation != token || !active || isFinishing) return session.close()
                    capture = session
                    try {
                        session.setRepeatingRequest(request, null, null)
                    } catch (_: Exception) {
                        fail("相机预览失败，请重新扫码")
                    }
                }

                override fun onConfigureFailed(session: CameraCaptureSession) {
                    session.close()
                    if (generation == token) fail("相机预览失败，请重新扫码")
                }
            }, null)
        } catch (_: Exception) {
            fail("相机预览失败，请重新扫码")
        }
    }

    private fun stopCamera() {
        generation++
        capture?.close()
        capture = null
        camera?.close()
        camera = null
        surface?.release()
        surface = null
        reader?.let { frames ->
            frames.setOnImageAvailableListener(null, null)
            // Close behind any decode already reading the current image buffer.
            decoderHandler.post { frames.close() }
        }
        reader = null
    }

    override fun onPause() {
        active = false
        stopCamera()
        super.onPause()
    }

    override fun onDestroy() {
        stopCamera()
        decoderThread.quitSafely()
        super.onDestroy()
    }

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) = startIfReady()
    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) {
        stopCamera()
        startIfReady()
    }
    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) = Unit
    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        stopCamera()
        return true
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    private inner class ScanGuide(context: Context) : View(context) {
        private val pen = Paint(Paint.ANTI_ALIAS_FLAG)
        private val mask = Path()
        private val box = RectF()

        init {
            contentDescription = "将另一台设备的配对码放入框内"
        }

        override fun onDraw(canvas: Canvas) {
            val side = minOf(width * .76f, height * .52f, dp(352).toFloat())
            val x = width / 2f
            val y = height * .48f
            val radius = dp(18).toFloat()
            box.set(x - side / 2, y - side / 2, x + side / 2, y + side / 2)
            mask.rewind()
            mask.fillType = Path.FillType.EVEN_ODD
            mask.addRect(0f, 0f, width.toFloat(), height.toFloat(), Path.Direction.CW)
            mask.addRoundRect(box, radius, radius, Path.Direction.CW)
            pen.style = Paint.Style.FILL
            pen.color = 0xAC000000.toInt()
            canvas.drawPath(mask, pen)
            pen.style = Paint.Style.STROKE
            pen.color = Color.WHITE
            pen.strokeWidth = dp(2).toFloat()
            canvas.drawRoundRect(box, radius, radius, pen)
            pen.style = Paint.Style.FILL
            pen.textSize = minOf(dp(15).toFloat(), width / 14f)
            pen.textAlign = Paint.Align.CENTER
            canvas.drawText(contentDescription.toString(), x, box.bottom + dp(38), pen)
        }
    }

    companion object {
        const val CODE = "pairingCode"
        const val ERROR = "scannerError"
        private const val CAMERA_PERMISSION = 19
    }
}
