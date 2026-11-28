package io.crates.keyring

import android.content.Context

/**
 * JNI hook of the `android-native-keyring-store` crate, which is linked into
 * libtessera_bridge.so. The package and name must stay exactly as they are.
 */
class Keyring {
    companion object {
        init {
            System.loadLibrary("tessera_bridge")
        }

        external fun initializeNdkContext(context: Context)
    }
}
