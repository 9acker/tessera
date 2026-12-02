package chat.tessera.tessera

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import java.io.File

/**
 * Receives photos, videos and text (links from a browser) shared from other apps
 * ("Share" → Tessera). Dart can't read `content://` URIs and our read permission only
 * lasts as long as this activity, so the files are copied into the cache first; then
 * [MainActivity] gets their paths and the text (one instance: shares must not start a
 * second app with its own engine).
 */
class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val uris = sharedUris(intent)
        val text = sharedText(intent)
        if (uris.isEmpty()) {
            if (text != null) open(emptyList(), text)
            finish()
            return
        }
        Thread {
            val paths = copy(uris)
            runOnUiThread {
                if (paths.isNotEmpty()) open(paths, text)
                finish()
            }
        }.start()
    }

    private fun open(paths: List<String>, text: String?) {
        startActivity(
            Intent(this, MainActivity::class.java)
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP,
                )
                .putExtra(EXTRA_PATHS, paths.toTypedArray())
                .putExtra(EXTRA_TEXT, text),
        )
    }

    /**
     * The shared text: a browser shares the page's address here (and its title as the
     * subject, which is only used when there's no text).
     */
    private fun sharedText(intent: Intent): String? =
        (intent.getCharSequenceExtra(Intent.EXTRA_TEXT) ?: intent.getStringExtra(Intent.EXTRA_SUBJECT))
            ?.toString()?.trim()?.takeIf { it.isNotEmpty() }

    private fun sharedUris(intent: Intent): List<Uri> = when (intent.action) {
        Intent.ACTION_SEND -> listOfNotNull(
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            },
        )
        Intent.ACTION_SEND_MULTIPLE ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }.orEmpty()
        else -> emptyList()
    }

    /** Copies into `cache/shared/<time>/`, keeping names (and so the type) where known. */
    private fun copy(uris: List<Uri>): List<String> {
        val root = File(cacheDir, "shared")
        cleanUp(root)
        val dir = File(root, System.currentTimeMillis().toString()).apply { mkdirs() }
        val used = mutableSetOf<String>()
        return uris.mapIndexedNotNull { i, uri ->
            try {
                var name = safeName(displayName(uri)) ?: "shared-${i + 1}"
                if (!name.contains('.')) {
                    val ext = contentResolver.getType(uri)
                        ?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
                    if (ext != null) name += ".$ext"
                }
                while (!used.add(name)) name = "${i + 1}-$name"
                val target = File(dir, name)
                val input = contentResolver.openInputStream(uri) ?: return@mapIndexedNotNull null
                input.use { inp -> target.outputStream().use { inp.copyTo(it) } }
                target.absolutePath
            } catch (e: Exception) {
                Log.w("tessera", "can't read the shared file $uri: $e")
                null
            }
        }
    }

    private fun displayName(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    } catch (_: Exception) {
        null
    } ?: uri.lastPathSegment

    /** No folders, nothing hidden: the name is the other app's to choose. */
    private fun safeName(name: String?): String? =
        name?.substringAfterLast('/')?.trimStart('.')?.takeIf { it.isNotBlank() }

    /** Copies from earlier shares are sent by now (Rust reads them when sending). */
    private fun cleanUp(root: File) {
        val dayAgo = System.currentTimeMillis() - 24 * 60 * 60 * 1000
        root.listFiles()?.forEach { if (it.lastModified() < dayAgo) it.deleteRecursively() }
    }

    companion object {
        const val EXTRA_PATHS = "chat.tessera.tessera.SHARED_PATHS"
        const val EXTRA_TEXT = "chat.tessera.tessera.SHARED_TEXT"
    }
}
