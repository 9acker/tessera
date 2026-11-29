import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Lightweight timing marks, printed to the app log as `perf: …` lines.
///
/// Times are measured until the next frame is drawn, i.e. what the user sees.
class Perf {
  Perf._();

  /// Since the Dart side started.
  static final appStart = Stopwatch()..start();

  /// Logs frames that miss 60 fps, with where the time went (build on the UI
  /// thread, raster on the GPU thread). Call once at startup.
  static void watchFrames() {
    SchedulerBinding.instance.addTimingsCallback((timings) {
      for (final t in timings) {
        final total = t.totalSpan.inMilliseconds;
        if (total < 25) continue;
        debugPrint(
          'perf: slow frame $total ms '
          '(build ${t.buildDuration.inMilliseconds} ms, raster ${t.rasterDuration.inMilliseconds} ms, '
          'waiting ${t.vsyncOverhead.inMilliseconds} ms)',
        );
      }
    });
  }

  static void mark(String what, Stopwatch since, {String extra = ''}) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      debugPrint('perf: $what ${since.elapsedMilliseconds} ms$extra');
    });
  }
}
