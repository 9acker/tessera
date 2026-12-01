package chat.tessera.tessera

import android.content.Context
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import java.io.File

/**
 * Makes videos small enough for phones before they're sent (standard quality):
 * H.264 at most 720 px on the short side, ~2.5 Mbit/s, AAC audio, with the
 * phone's hardware encoder (Media3 Transformer). Videos that are already that
 * small are sent as they are.
 */
object VideoCompressor {
    private const val SHORT_SIDE = 720
    private const val BITRATE = 2_500_000

    /** Above this (with a small enough picture) a video is still re-encoded. */
    private const val MAX_BITRATE = 3_500_000

    /**
     * Compresses [input] into the cache; [done] gets the new path, the input's
     * path if it's small already, or the error. Call on the main thread.
     */
    fun compress(
        context: Context,
        input: String,
        onProgress: (Int) -> Unit,
        done: (Result<String>) -> Unit,
    ) {
        val (shortSide, bitrate) = try {
            measure(input)
        } catch (e: Exception) {
            done(Result.failure(e))
            return
        }
        if (shortSide in 1..SHORT_SIDE && bitrate in 1..MAX_BITRATE) {
            done(Result.success(input))
            return
        }

        val root = File(context.cacheDir, "compressed")
        val dayAgo = System.currentTimeMillis() - 24 * 60 * 60 * 1000
        root.listFiles()?.forEach { if (it.lastModified() < dayAgo) it.deleteRecursively() }
        // A folder per video: the file keeps its name for the recipient.
        val dir = File(root, System.nanoTime().toString()).apply { mkdirs() }
        val output = File(dir, File(input).nameWithoutExtension + ".mp4")

        // Never scale up: small but heavy videos only get the lower bitrate.
        val effects = if (shortSide > SHORT_SIDE) {
            Effects(listOf(), listOf(Presentation.createForShortSide(SHORT_SIDE)))
        } else {
            Effects.EMPTY
        }
        val item = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(input))))
            .setEffects(effects)
            .build()

        val handler = Handler(Looper.getMainLooper())
        var finished = false
        val transformer = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setEncoderFactory(
                DefaultEncoderFactory.Builder(context)
                    .setRequestedVideoEncoderSettings(
                        VideoEncoderSettings.Builder().setBitrate(BITRATE).build(),
                    )
                    .build(),
            )
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, result: ExportResult) {
                    finished = true
                    Log.i("tessera", "video compressed: ${File(input).length()} → ${output.length()} bytes")
                    done(Result.success(output.absolutePath))
                }

                override fun onError(
                    composition: Composition,
                    result: ExportResult,
                    exception: ExportException,
                ) {
                    finished = true
                    output.delete()
                    done(Result.failure(exception))
                }
            })
            .build()
        transformer.start(item, output.absolutePath)

        val progress = ProgressHolder()
        handler.post(object : Runnable {
            override fun run() {
                if (finished) return
                if (transformer.getProgress(progress) == Transformer.PROGRESS_STATE_AVAILABLE) {
                    onProgress(progress.progress)
                }
                handler.postDelayed(this, 300)
            }
        })
    }

    /** Short side in pixels (as shown, rotation aside) and bitrate in bit/s. */
    private fun measure(path: String): Pair<Int, Int> {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(path)
            fun int(key: Int) = retriever.extractMetadata(key)?.toIntOrNull() ?: 0
            val width = int(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
            val height = int(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
            return Pair(minOf(width, height), int(MediaMetadataRetriever.METADATA_KEY_BITRATE))
        } finally {
            retriever.release()
        }
    }
}
