package chat.tessera.tessera

import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    /** The user's ringtone while a call rings (silent mode applies: ring stream). */
    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null

    /** Vibrates like a phone call (1 s on, 1 s off) unless the phone is silent;
     * as ringtone vibration, so the user's setting for calls applies. */
    private fun vibrateForCall() {
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (audio.ringerMode == AudioManager.RINGER_MODE_SILENT) return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val v = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }
        if (!v.hasVibrator()) return
        val effect = VibrationEffect.createWaveform(longArrayOf(0, 1000, 1000), 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            v.vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_RINGTONE))
        } else {
            @Suppress("DEPRECATION")
            v.vibrate(
                effect,
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build(),
            )
        }
        vibrator = v
    }

    /**
     * Tells Dart when the system stops our screen capture (Android's "stop
     * sharing"): flutter_webrtc 1.6.3 gets that callback but does nothing with
     * it, so the call kept a black screen. Its classes are kept from R8 (its
     * consumer ProGuard rules), so the fields can be reached by name.
     */
    private fun watchScreenCapture(engine: FlutterEngine, channel: MethodChannel): Boolean = try {
        @Suppress("UNCHECKED_CAST")
        val pluginClass = Class.forName("com.cloudwebrtc.webrtc.FlutterWebRTCPlugin") as Class<out FlutterPlugin>
        val plugin = engine.plugins.get(pluginClass) ?: error("no flutter_webrtc plugin")
        val handler = field(plugin, "methodCallHandler") ?: error("no methodCallHandler")
        val media = field(handler, "getUserMediaImpl") ?: error("no getUserMediaImpl")
        val capturers = field(media, "mVideoCapturers") as? Map<*, *> ?: error("no mVideoCapturers")
        var watched = 0
        for (info in capturers.values) {
            if (info == null || field(info, "isScreenCapture") != true) continue
            val capturer = field(info, "capturer") ?: continue
            val projection = field(capturer, "mediaProjection") as? MediaProjection ?: continue
            projection.registerCallback(
                object : MediaProjection.Callback() {
                    override fun onStop() {
                        channel.invokeMethod("screenShareStopped", null)
                    }
                },
                Handler(Looper.getMainLooper()),
            )
            watched++
        }
        watched > 0
    } catch (e: Throwable) {
        Log.w("tessera", "can't watch the screen capture: $e")
        false
    }

    private fun field(target: Any, name: String): Any? {
        var type: Class<*>? = target.javaClass
        while (type != null) {
            try {
                return type.getDeclaredField(name).apply { isAccessible = true }.get(target)
            } catch (_: NoSuchFieldException) {
                type = type.superclass
            }
        }
        return null
    }

    /**
     * Files and text shared from another app (see [ShareActivity]), until Dart takes
     * them: `{"paths": [...], "text": ...}`.
     */
    private var shared: Map<String, Any?>? = null
    private var shareChannel: MethodChannel? = null

    private fun takeShare(intent: Intent?) {
        val paths = intent?.getStringArrayExtra(ShareActivity.EXTRA_PATHS) ?: return
        val text = intent.getStringExtra(ShareActivity.EXTRA_TEXT)
        // Not again after a restart.
        intent.removeExtra(ShareActivity.EXTRA_PATHS)
        intent.removeExtra(ShareActivity.EXTRA_TEXT)
        shared = mapOf("paths" to paths.toList(), "text" to text)
        shareChannel?.invokeMethod("shared", null)
    }

    /**
     * The intent that shares `text` and the files at `paths` with another app. The files
     * are copied into `cache/outgoing/<time>/` first: our own files stay private, and
     * the copy is what [ShareFileProvider] hands out. Copies older than a day go.
     */
    private fun shareOut(text: String?, paths: List<String>, types: List<String?>): Intent {
        val root = File(cacheDir, "outgoing")
        val dayAgo = System.currentTimeMillis() - 24 * 60 * 60 * 1000
        root.listFiles()?.forEach { if (it.lastModified() < dayAgo) it.deleteRecursively() }
        val dir = File(root, System.currentTimeMillis().toString()).apply { mkdirs() }
        val used = mutableSetOf<String>()
        val uris = ArrayList<Uri>()
        paths.forEachIndexed { i, path ->
            val source = File(path)
            var name = source.name
            while (!used.add(name)) name = "${i + 1}-$name"
            val copy = File(dir, name)
            source.copyTo(copy)
            uris.add(FileProvider.getUriForFile(this, "$packageName.share", copy))
        }
        val known = types.filterNotNull()
        val type = when {
            uris.isEmpty() -> "text/plain"
            known.size == uris.size && known.distinct().size == 1 -> known.first()
            known.size == uris.size && known.map { it.substringBefore('/') }.distinct().size == 1 ->
                known.first().substringBefore('/') + "/*"
            else -> "*/*"
        }
        val intent = when (uris.size) {
            0 -> Intent(Intent.ACTION_SEND)
            1 -> Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, uris[0])
            else -> Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
        }
        intent.type = type
        if (!text.isNullOrEmpty()) intent.putExtra(Intent.EXTRA_TEXT, text)
        if (uris.isNotEmpty()) {
            // The grant reaches the chosen app through the clip data.
            val clip = ClipData.newRawUri(null, uris[0])
            uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
            intent.clipData = clip
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return intent
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        takeShare(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        shareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tessera/share").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "take" -> {
                        result.success(shared)
                        shared = null
                    }
                    "send" -> {
                        val text = call.argument<String>("text")
                        val paths = call.argument<List<String>>("paths").orEmpty()
                        val types = call.argument<List<String?>>("types").orEmpty()
                        Thread {
                            try {
                                val intent = shareOut(text, paths, types)
                                runOnUiThread {
                                    startActivity(Intent.createChooser(intent, null))
                                    result.success(null)
                                }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("share", e.toString(), null) }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
        }
        takeShare(intent)
        // Standard quality: videos are made smaller before they're sent.
        val video = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tessera/video")
        video.setMethodCallHandler { call, result ->
            when (call.method) {
                "compress" -> {
                    val path = call.argument<String>("path")!!
                    VideoCompressor.compress(
                        this,
                        path,
                        onProgress = { video.invokeMethod("progress", mapOf("path" to path, "percent" to it)) },
                        done = { r ->
                            r.fold(
                                { result.success(it) },
                                { result.error("compress", it.toString(), null) },
                            )
                        },
                    )
                }
                else -> result.notImplemented()
            }
        }
        // Calls keep running in the background (see CallService).
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tessera/call_service")
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        CallService.start(
                            this,
                            call.argument<String>("title") ?: "Call",
                            call.argument<Boolean>("screen") ?: false,
                        )
                        result.success(null)
                    }
                    "stop" -> {
                        CallService.stop(this)
                        result.success(null)
                    }
                    "ring" -> {
                        ringtone?.stop()
                        val uri = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_RINGTONE)
                        ringtone = RingtoneManager.getRingtone(this, uri)?.apply {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) isLooping = true
                            play()
                        }
                        vibrator?.cancel()
                        vibrateForCall()
                        result.success(null)
                    }
                    "watchScreenCapture" -> result.success(watchScreenCapture(flutterEngine, channel))
                    "isLocked" -> {
                        val keyguard = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
                        result.success(keyguard.isKeyguardLocked)
                    }
                    "overLockScreen" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                            setShowWhenLocked(on)
                            setTurnScreenOn(on)
                        }
                        result.success(null)
                    }
                    "unlock" -> {
                        val keyguard = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
                        if (!keyguard.isKeyguardLocked || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                            result.success(!keyguard.isKeyguardLocked)
                        } else {
                            keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                                override fun onDismissSucceeded() = result.success(true)
                                override fun onDismissCancelled() = result.success(false)
                                override fun onDismissError() = result.success(false)
                            })
                        }
                    }
                    "toBackground" -> {
                        moveTaskToBack(true)
                        result.success(null)
                    }
                    "canRingWhenLocked" -> {
                        val notifications = getSystemService(NotificationManager::class.java)
                        result.success(
                            Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE ||
                                notifications.canUseFullScreenIntent(),
                        )
                    }
                    "allowRingWhenLocked" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                            startActivity(
                                Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT)
                                    .setData(Uri.parse("package:$packageName")),
                            )
                        }
                        result.success(null)
                    }
                    "silence" -> {
                        ringtone?.stop()
                        ringtone = null
                        vibrator?.cancel()
                        vibrator = null
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
