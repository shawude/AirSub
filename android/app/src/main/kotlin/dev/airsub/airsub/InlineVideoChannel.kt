package dev.airsub.airsub

import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File

/** Local playback only. The texture and player have the same lifetime and ID. */
internal class InlineVideoChannel(
    engine: FlutterEngine,
    private val storage: AirSubStorage,
    private val foreground: () -> Boolean,
) : MethodChannel.MethodCallHandler {
    private val registry: TextureRegistry = engine.renderer
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "airsub/video")
    private val main = Handler(Looper.getMainLooper())
    private val players = mutableMapOf<Long, Clip>()

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "create") {
            val file = try {
                storage.videoFile(requireNotNull(call.argument<String>("path")))
            } catch (_: Exception) {
                result.error("video", "视频已失效或格式不受支持", null)
                return
            }
            val clip = try {
                Clip(registry.createSurfaceTexture(), result)
            } catch (_: Exception) {
                result.error("video", "无法创建视频画面", null)
                return
            }
            players[clip.id] = clip
            clip.prepare(file)
            return
        }

        val clip = players[call.argument<Number>("id")?.toLong()]
        if (clip == null) {
            result.success(false)
            return
        }
        when (call.method) {
            "play", "replay" -> {
                if (foreground()) players.values.filter { it !== clip }.forEach { it.pause() }
                result.success(foreground() && clip.play(call.method == "replay"))
            }
            "pause" -> result.success(clip.pause())
            "dispose" -> {
                clip.release()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    fun pauseAll() = players.values.toList().forEach { it.pause() }

    fun close() {
        channel.setMethodCallHandler(null)
        players.values.toList().forEach { it.release() }
    }

    private inner class Clip(
        private val texture: TextureRegistry.SurfaceTextureEntry,
        private var pending: MethodChannel.Result?,
    ) {
        val id = texture.id()
        private var surface: Surface? = null
        private var player: MediaPlayer? = null
        private var playing = false
        private val timeout = Runnable { fail() }

        fun prepare(file: File) {
            try {
                val target = Surface(texture.surfaceTexture())
                surface = target
                val media = MediaPlayer()
                player = media
                media.setAudioAttributes(
                    AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build()
                )
                media.setSurface(target)
                // setDataSource duplicates the local file descriptor. No URI grants or network.
                file.inputStream().use { media.setDataSource(it.fd) }
                media.setOnErrorListener { _, _, _ -> fail(); true }
                media.setOnCompletionListener {
                    if (players[id] === this) {
                        playing = false
                        channel.invokeMethod("completed", mapOf("id" to id))
                    }
                }
                media.setOnPreparedListener {
                    if (players[id] !== this) return@setOnPreparedListener
                    main.removeCallbacks(timeout)
                    try {
                        val width = it.videoWidth
                        val height = it.videoHeight
                        if (width <= 0 || height <= 0) return@setOnPreparedListener fail()
                        texture.surfaceTexture().setDefaultBufferSize(width, height)
                        it.isLooping = false
                        it.seekTo(0)
                        pending?.success(mapOf("id" to id, "width" to width, "height" to height))
                        pending = null
                    } catch (_: RuntimeException) {
                        fail()
                    }
                }
                main.postDelayed(timeout, 12_000)
                media.prepareAsync()
            } catch (_: Exception) {
                fail()
            }
        }

        fun play(replay: Boolean): Boolean {
            val media = player ?: return false
            if (pending != null) return false
            return try {
                if (replay) media.seekTo(0)
                media.start()
                playing = true
                true
            } catch (_: IllegalStateException) {
                fail()
                false
            }
        }

        fun pause(): Boolean {
            if (!playing) return true
            return try {
                player?.pause()
                playing = false
                true
            } catch (_: IllegalStateException) {
                fail()
                false
            }
        }

        private fun fail() {
            if (players[id] !== this) return
            if (pending == null) channel.invokeMethod("error", mapOf("id" to id))
            release()
        }

        fun release() {
            if (players.remove(id) == null) return
            main.removeCallbacks(timeout)
            player?.release()
            player = null
            surface?.release()
            surface = null
            texture.release()
            pending?.error("video", "此视频无法播放，请检查格式或文件是否完整", null)
            pending = null
        }
    }
}
