# Called from Rust over JNI only, so R8 sees no use and would strip it; without
# it every TLS connection fails ("failed to call native verifier").
# See https://github.com/rustls/rustls-platform-verifier#android
-keep, includedescriptorclasses class org.rustls.platformverifier.** { *; }
