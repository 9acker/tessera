package chat.tessera.tessera

import io.crates.keyring.Keyring
import android.app.Application

/**
 * Runs before anything else in the process: the activity, and also a headless start
 * by a UnifiedPush message. Rust needs the Android context before it touches the
 * keyring or makes an HTTPS request.
 */
class TesseraApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        Keyring.initializeNdkContext(applicationContext)
        NativeInit.initTls(applicationContext)
    }
}
