import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Decoded frames of one animation, at one size.
class Frames {
  Frames._(this.images, this.ends, this.bytes);

  final List<ui.Image> images;

  /// When each frame ends, from the start of a loop.
  final List<Duration> ends;

  /// Memory used, for the cache budget.
  final int bytes;

  Duration get loop => ends.last;

  /// Freed by the cache; painters skip it (a safety net, see [FrameCache]).
  bool get disposed => _disposed;
  bool _disposed = false;

  /// The frame to show at [t] since the animation started.
  int frameAt(Duration t) {
    if (images.length == 1 || loop == Duration.zero) return 0;
    final inLoop = Duration(
      microseconds: t.inMicroseconds % loop.inMicroseconds,
    );
    var lo = 0, hi = ends.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (ends[mid] <= inLoop) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// How long until the frame after [t] starts.
  Duration untilNextFrame(Duration t) {
    final inLoop = Duration(
      microseconds: t.inMicroseconds % loop.inMicroseconds,
    );
    return ends[frameAt(t)] - inLoop;
  }

  void _dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final i in images) {
      i.dispose();
    }
  }
}

/// Decodes animations once and keeps their frames, so playing them is only drawing.
///
/// Re-decoding every frame of every loop (what `Image` does) kept Flutter's UI
/// thread busy with ~20 animated stickers on screen. Frames are decoded at display
/// size, and the cache drops the least recently used animations past [budgetBytes]
/// (frames still on screen stay until their widgets let go).
class FrameCache {
  FrameCache({this.budgetBytes = 192 << 20});

  final int budgetBytes;

  /// Least recently used first.
  final _entries = <String, _Entry>{};
  int _bytes = 0;

  /// Longer animations play as their first frames only, to bound memory.
  static const maxFrames = 240;

  /// Frames of the animation in [bytes], decoded to fit a [box] of device pixels
  /// (keeping the aspect ratio; [cover] fills the box instead).
  ///
  /// The ticket keeps the frames alive from this moment until
  /// [FrameTicket.release], even before decoding has finished: nothing anyone has
  /// asked for is ever freed (painting freed frames crashed the engine).
  FrameTicket acquire(
    String key,
    Uint8List bytes, {
    required Size box,
    bool cover = false,
    bool firstFrameOnly = false,
  }) {
    final cacheKey =
        '$key|${box.width.round()}x${box.height.round()}|$cover|$firstFrameOnly';
    var entry = _entries.remove(cacheKey);
    if (entry == null) {
      final e = entry = _Entry();
      e.future = _decode(bytes, box, cover, firstFrameOnly ? 1 : maxFrames)
          .then((frames) {
            e.frames = frames;
            if (!e.evicted) _bytes += frames.bytes;
            if (e.evicted && e.users == 0) _disposeLater(frames);
            _evict();
            return frames;
          });
      e.future.catchError((Object _) {
        _entries.remove(cacheKey);
        return Frames._(const [], const [Duration.zero], 0);
      });
    }
    _entries[cacheKey] = entry;
    entry.users++;
    return FrameTicket._(this, entry);
  }

  void _release(_Entry e) {
    e.users--;
    if (e.users > 0) return;
    final frames = e.frames;
    if (e.evicted) {
      if (frames != null) _disposeLater(frames);
    } else {
      _evict();
    }
  }

  void _evict() {
    for (final key in _entries.keys.toList()) {
      if (_bytes <= budgetBytes) break;
      final e = _entries[key]!;
      final frames = e.frames;
      // In use (or still decoding, i.e. just asked for): keep.
      if (e.users > 0 || frames == null) continue;
      _entries.remove(key);
      e.evicted = true;
      _bytes -= frames.bytes;
      _disposeLater(frames);
    }
  }

  /// Frees after the current frame, when no painter from it can still draw them.
  static void _disposeLater(Frames frames) {
    SchedulerBinding.instance.addPostFrameCallback((_) => frames._dispose());
    SchedulerBinding.instance.scheduleFrame();
  }

  static Future<Frames> _decode(
    Uint8List bytes,
    Size box,
    bool cover,
    int maxFrames,
  ) async {
    // Flutter's own API for "decode to a size based on the intrinsic size"; it
    // manages the buffer and descriptor lifetimes (doing that by hand crashed).
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (w, h) {
        // Fit (or cover) the box, never scale up, keep the aspect ratio.
        final sx = box.width / w, sy = box.height / h;
        var scale = cover ? (sx > sy ? sx : sy) : (sx < sy ? sx : sy);
        if (scale > 1) scale = 1;
        return ui.TargetImageSize(
          width: (w * scale).ceil().clamp(1, w),
          height: (h * scale).ceil().clamp(1, h),
        );
      },
    );
    final images = <ui.Image>[];
    final ends = <Duration>[];
    var at = Duration.zero;
    var size = 0;
    try {
      final count = codec.frameCount.clamp(1, maxFrames);
      for (var i = 0; i < count; i++) {
        final frame = await codec.getNextFrame();
        images.add(frame.image);
        size += frame.image.width * frame.image.height * 4;
        // Like browsers: tiny delays mean "as fast as the author dared", i.e. 100 ms.
        var d = frame.duration;
        if (d <= const Duration(milliseconds: 10)) {
          d = const Duration(milliseconds: 100);
        }
        at += d;
        ends.add(at);
      }
    } catch (_) {
      for (final i in images) {
        i.dispose();
      }
      rethrow;
    } finally {
      codec.dispose();
    }
    return Frames._(images, ends, size);
  }
}

class _Entry {
  late Future<Frames> future;
  Frames? frames;
  int users = 0;
  bool evicted = false;
}

/// A claim on one animation's frames; [release] when no longer shown.
class FrameTicket {
  FrameTicket._(this._cache, this._entry);

  final FrameCache _cache;
  final _Entry _entry;
  bool _released = false;

  Future<Frames> get frames => _entry.future;

  void release() {
    if (_released) return;
    _released = true;
    _cache._release(_entry);
  }
}

/// Shows decoded [frames], playing them if there are several. Pauses when its
/// subtree's tickers are muted (route covered, `TickerMode` off).
class AnimatedFrames extends StatefulWidget {
  const AnimatedFrames({
    super.key,
    required this.frames,
    this.fit = BoxFit.contain,
  });

  final Frames frames;
  final BoxFit fit;

  @override
  State<AnimatedFrames> createState() => _AnimatedFramesState();
}

class _AnimatedFramesState extends State<AnimatedFrames>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _frame = ValueNotifier<int>(0);

  /// Start of the animation, shared by all so identical stickers play in step.
  static final _clock = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(AnimatedFrames old) {
    super.didUpdateWidget(old);
    if (!identical(old.frames, widget.frames)) _restart();
  }

  void _restart() {
    _ticker.stop();
    _frame.value = widget.frames.frameAt(_clock.elapsed);
    if (widget.frames.images.length > 1) _ticker.start();
  }

  void _tick(Duration _) {
    // The ticker fires every vsync; only repaint when the frame changes.
    final i = widget.frames.frameAt(_clock.elapsed);
    if (i != _frame.value) _frame.value = i;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        painter: _FramePainter(widget.frames, _frame, widget.fit),
        size: Size.infinite,
      ),
    );
  }
}

class _FramePainter extends CustomPainter {
  _FramePainter(this.frames, this.frame, this.fit) : super(repaint: frame);

  final Frames frames;
  final ValueNotifier<int> frame;
  final BoxFit fit;

  @override
  void paint(Canvas canvas, Size size) {
    if (frames.images.isEmpty || frames.disposed) return;
    final image = frames.images[frame.value.clamp(0, frames.images.length - 1)];
    paintImage(
      canvas: canvas,
      rect: Offset.zero & size,
      image: image,
      fit: fit,
      filterQuality: FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      !identical(old.frames, frames) || old.fit != fit;
}
