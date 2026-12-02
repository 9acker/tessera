plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "chat.tessera.tessera"
    // androidx.core 1.19 (via flutter_local_notifications) needs 37; flutter default is 36.
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // flutter_local_notifications uses java.time APIs.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "chat.tessera.tessera"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Test runs (scripts/call-media-test) install as a separate app, so they
        // never replace the real one and its session on the phone.
        val testApp = System.getenv("TESSERA_APPLICATION_ID_SUFFIX")
        testApp?.let { applicationIdSuffix = it }
        manifestPlaceholders["appLabel"] = if (testApp == null) "tessera" else "Tessera Test"

        // Only the ABIs Flutter builds for (`--target-platform`; our APKs are
        // arm64 only). Plugins like flutter_webrtc ship x86_64 and 32-bit ARM
        // libraries too, 23 MB of the APK that no phone running it could use.
        val abis = mapOf(
            "android-arm64" to "arm64-v8a",
            "android-arm" to "armeabi-v7a",
            "android-x64" to "x86_64",
        )
        (project.findProperty("target-platform") as String?)
            ?.split(',')
            ?.mapNotNull { abis[it.trim()] }
            ?.takeIf { it.isNotEmpty() }
            ?.let { ndk { abiFilters += it } }
    }

    // The release key comes from the environment (CI: repository secrets, see
    // RELEASING.md). Without it, release builds are signed with the debug key so
    // local `scripts/build-android` keeps working; CI refuses to ship those.
    val releaseKeystore = System.getenv("TESSERA_KEYSTORE")?.takeIf { it.isNotEmpty() }
    signingConfigs {
        if (releaseKeystore != null) {
            create("release") {
                storeFile = file(releaseKeystore)
                storePassword = System.getenv("TESSERA_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("TESSERA_KEY_ALIAS")
                keyPassword = System.getenv("TESSERA_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (releaseKeystore != null) "release" else "debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Kotlin half of rustls-platform-verifier (TLS certificate checks through Android).
// Its version must equal the `rustls-platform-verifier-android` crate in Cargo.lock.
repositories {
    maven {
        url = uri("https://github.com/rustls/rustls-platform-verifier/raw/maven-archive/android-release-support/maven/")
    }
}

abstract class RustlsVersion : ValueSource<String, RustlsVersion.Params> {
    interface Params : ValueSourceParameters {
        val lockFile: RegularFileProperty
    }

    override fun obtain(): String {
        val crate = "rustls-platform-verifier-android"
        val lines = parameters.lockFile.get().asFile.readLines()
        val idx = lines.indexOfFirst { it.trim() == "name = \"$crate\"" }
        return lines.drop(idx + 1).takeIf { idx >= 0 }
            ?.firstOrNull { it.trimStart().startsWith("version = ") }
            ?.substringAfter('"')?.substringBefore('"')
            ?: error("$crate not found in Cargo.lock")
    }
}

val rustlsPlatformVerifierVersion = providers.of(RustlsVersion::class.java) {
    parameters.lockFile.set(rootProject.layout.projectDirectory.file("../../Cargo.lock"))
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("org.rustls:rustls-platform-verifier:${rustlsPlatformVerifierVersion.get()}")
    // Compressing videos before sending (VideoCompressor). Same version as the
    // ExoPlayer that video_player_android brings: Media3 modules must match.
    // FileProvider for sharing messages to other apps (ShareFileProvider); the
    // version comes from the plugins (androidx.core 1.19).
    implementation("androidx.core:core:1.13.1")
    implementation("androidx.media3:media3-transformer:1.9.2")
    implementation("androidx.media3:media3-effect:1.9.2")
    implementation("androidx.media3:media3-common:1.9.2")
}
