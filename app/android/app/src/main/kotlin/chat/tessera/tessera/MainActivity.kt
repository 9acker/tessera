package chat.tessera.tessera

import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /** The user's ringtone while a call rings (silent mode applies: ring stream). */
    private var ringtone: Ringtone? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Calls keep running in the background (see CallService).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tessera/call_service")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        CallService.start(this, call.argument<String>("title") ?: "Call")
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
                        result.success(null)
                    }
                    "silence" -> {
                        ringtone?.stop()
                        ringtone = null
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
