package chat.tessera.tessera

import android.os.Bundle
import io.crates.keyring.Keyring
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // Must run before Rust touches the keyring (RustLib.init in Dart).
        Keyring.initializeNdkContext(applicationContext)
        super.onCreate(savedInstanceState)
    }
}
