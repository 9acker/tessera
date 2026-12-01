package chat.tessera.tessera

import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Calls keep running in the background (see CallService).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tessera/call_service")
            .setMethodCallHandler { call, result ->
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
