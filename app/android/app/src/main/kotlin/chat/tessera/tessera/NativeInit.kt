package chat.tessera.tessera

import android.content.Context

/** JNI hooks in libtessera_bridge.so (`app/rust/src/android.rs`). */
object NativeInit {
    init {
        System.loadLibrary("tessera_bridge")
    }

    @JvmStatic
    external fun initTls(context: Context)
}
