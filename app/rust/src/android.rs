//! JNI hooks the Android app calls at process start (`TesseraApplication`).

use jni::errors::ThrowRuntimeExAndDefault;
use jni::jni_mangle;
use jni::objects::{JClass, JObject};
use jni::EnvUnowned;

/// Hands the app context to rustls-platform-verifier, which checks TLS
/// certificates with Android's own verifier (its Kotlin part ships as the
/// `org.rustls:rustls-platform-verifier` AAR). Without it every HTTPS request panics.
#[jni_mangle("chat.tessera.tessera.NativeInit")]
pub fn init_tls<'caller>(
    mut unowned_env: EnvUnowned<'caller>,
    _class: JClass<'caller>,
    context: JObject<'caller>,
) {
    unowned_env
        .with_env(|env| rustls_platform_verifier::android::init_with_env(env, context))
        .resolve::<ThrowRuntimeExAndDefault>();
}
