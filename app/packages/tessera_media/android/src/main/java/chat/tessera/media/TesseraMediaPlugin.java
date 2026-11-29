package chat.tessera.media;

import android.graphics.Bitmap;
import android.media.MediaMetadataRetriever;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

import androidx.annotation.NonNull;

import java.io.ByteArrayOutputStream;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** Probes video and audio files with MediaMetadataRetriever, off the main thread. */
public class TesseraMediaPlugin implements FlutterPlugin, MethodChannel.MethodCallHandler {
  private MethodChannel channel;
  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private final Handler main = new Handler(Looper.getMainLooper());

  @Override
  public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
    channel = new MethodChannel(binding.getBinaryMessenger(), "tessera/media");
    channel.setMethodCallHandler(this);
  }

  @Override
  public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
    channel.setMethodCallHandler(null);
  }

  @Override
  public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
    if (!call.method.equals("probe")) {
      result.notImplemented();
      return;
    }
    final String path = call.argument("path");
    final boolean video = Boolean.TRUE.equals(call.argument("video"));
    final Integer maxSideArg = call.argument("maxSide");
    final int maxSide = maxSideArg == null ? 800 : maxSideArg;
    worker.execute(() -> {
      try {
        Map<String, Object> out = probe(path, video, maxSide);
        main.post(() -> result.success(out));
      } catch (Exception e) {
        main.post(() -> result.error("probe", String.valueOf(e.getMessage()), null));
      }
    });
  }

  private static Map<String, Object> probe(String path, boolean video, int maxSide)
      throws Exception {
    MediaMetadataRetriever r = new MediaMetadataRetriever();
    try {
      r.setDataSource(path);
      Map<String, Object> out = new HashMap<>();
      Long duration = number(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION));
      if (duration != null) out.put("durationMs", (int) Math.min(duration, Integer.MAX_VALUE));
      if (!video) return out;

      Long w = number(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH));
      Long h = number(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT));
      Long rotation = number(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION));
      if (rotation != null && (rotation == 90 || rotation == 270)) {
        Long t = w;
        w = h;
        h = t;
      }
      if (w != null) out.put("width", w.intValue());
      if (h != null) out.put("height", h.intValue());

      // A little in, past fade-ins and black first frames.
      long atMs = duration == null ? 0 : Math.min(1000, duration / 10);
      Bitmap frame = Build.VERSION.SDK_INT >= 27
          ? r.getScaledFrameAtTime(atMs * 1000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, maxSide, maxSide)
          : r.getFrameAtTime(atMs * 1000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC);
      if (frame != null) {
        ByteArrayOutputStream jpeg = new ByteArrayOutputStream();
        frame.compress(Bitmap.CompressFormat.JPEG, 80, jpeg);
        frame.recycle();
        out.put("frame", jpeg.toByteArray());
      }
      return out;
    } finally {
      r.release();
    }
  }

  private static Long number(String s) {
    if (s == null) return null;
    try {
      return Long.parseLong(s.trim());
    } catch (NumberFormatException e) {
      return null;
    }
  }
}
