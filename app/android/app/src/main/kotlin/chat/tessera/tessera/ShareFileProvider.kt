package chat.tessera.tessera

import androidx.core.content.FileProvider

/**
 * Hands files to other apps when the user shares messages (see `MainActivity.shareOut`).
 * A class of our own, so the manifest's provider can't clash with a plugin's FileProvider.
 */
class ShareFileProvider : FileProvider(R.xml.share_paths)
