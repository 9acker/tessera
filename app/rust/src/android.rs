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

/// Leaves the calls this process is in (`CallService`, when the app is swiped
/// away during a call: the Flutter engine with the call's media is gone, the
/// process isn't).
#[jni_mangle("chat.tessera.tessera.NativeInit")]
pub fn leave_calls<'caller>(_unowned_env: EnvUnowned<'caller>, _class: JClass<'caller>) {
    crate::api::calls::leave_all_calls();
}

/// Sends tracing's formatted lines to logcat (through the `android_logger`
/// flutter_rust_bridge sets up), one record per event, at the event's level.
pub(crate) struct Logcat;

impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for Logcat {
    type Writer = LogcatLine;

    fn make_writer(&'a self) -> LogcatLine {
        LogcatLine { level: log::Level::Info, buf: Vec::new() }
    }

    fn make_writer_for(&'a self, meta: &tracing::Metadata<'_>) -> LogcatLine {
        let level = match *meta.level() {
            tracing::Level::ERROR => log::Level::Error,
            tracing::Level::WARN => log::Level::Warn,
            tracing::Level::INFO => log::Level::Info,
            tracing::Level::DEBUG => log::Level::Debug,
            tracing::Level::TRACE => log::Level::Trace,
        };
        LogcatLine { level, buf: Vec::new() }
    }
}

pub(crate) struct LogcatLine {
    level: log::Level,
    buf: Vec<u8>,
}

impl std::io::Write for LogcatLine {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.buf.extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Drop for LogcatLine {
    fn drop(&mut self) {
        let line = String::from_utf8_lossy(&self.buf);
        // Straight to the logger: `log`'s max level (see `init_app`) is for the
        // crates logging through `log`; tracing has filtered already.
        log::logger().log(
            &log::Record::builder()
                .level(self.level)
                .target("tessera")
                .module_path_static(Some("tessera"))
                .args(format_args!("{}", line.trim_end()))
                .build(),
        );
    }
}
