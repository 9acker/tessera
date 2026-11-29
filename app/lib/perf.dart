import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Lightweight timing marks, printed to the app log as `perf: …` lines.
///
/// Times are measured until the next frame is drawn, i.e. what the user sees.
class Perf {
  Perf._();

  /// Since the Dart side started.
  static final appStart = Stopwatch()..start();

  static void mark(String what, Stopwatch since, {String extra = ''}) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      debugPrint('perf: $what ${since.elapsedMilliseconds} ms$extra');
    });
  }
}
