import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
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

  /// Decoding many animations at once blocked the UI thread for ~0.5 s when the
  /// picker opened. Two at a time, in request order (top of the screen first),
  /// keeps each step short; background warm-up runs one at a time and only when
  /// nothing on screen is waiting.
  static const maxDecodes = 2;
  int _running = 0;
  final _visible = Queue<_Entry>();
  final _background = Queue<_Entry>();

  /// Longer animations play as their first frames only, to bound memory.
  static const maxFrames = 240;

  /// Boxes are rounded up to steps of this many device pixels, so layouts a
  /// pixel apart share one decode.
  static const boxStep = 16.0;

  /// A decode up to this much larger (per side) serves a smaller box too:
  /// drawing scaled down is cheap, decoding again is not.
  static const reuseLarger = 1.5;

  static Size _bucket(Size box) => Size(
    (box.width / boxStep).ceil() * boxStep,
    (box.height / boxStep).ceil() * boxStep,
  );

  /// The cache key of a decode of [key] that can serve [box], if there is one.
  String? _reusable(String key, Size box, bool cover, bool firstFrameOnly) {
    String? best;
    var bestArea = double.infinity;
    for (final MapEntry(key: cacheKey, value: e) in _entries.entries) {
      if (e.key != key ||
          e.cover != cover ||
          e.firstFrameOnly != firstFrameOnly) {
        continue;
      }
      final b = e.box;
      final bigEnough =
          (b.width >= box.width && b.height >= box.height) || e.atFullSize;
      final notTooBig =
          b.width <= box.width * reuseLarger &&
          b.height <= box.height * reuseLarger;
      if (!bigEnough || !(notTooBig || e.atFullSize)) continue;
      final area = b.width * b.height;
      if (area < bestArea) {
        best = cacheKey;
        bestArea = area;
      }
    }
    return best;
  }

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
    final entry = _entry(
      key,
      bytes,
      box,
      cover,
      firstFrameOnly,
      background: false,
    );
    entry.users++;
    return FrameTicket._(this, entry);
  }

  /// Decodes in the background so a later [acquire] is instant (e.g. the picker's
  /// first stickers while a chat is open). Doesn't keep anything alive.
  void prefetch(
    String key,
    Uint8List bytes, {
    required Size box,
    bool cover = false,
  }) {
    if (_reusable(key, _bucket(box), cover, false) != null) return;
    _entry(key, bytes, box, cover, false, background: true);
  }

  _Entry _entry(
    String key,
    Uint8List bytes,
    Size requested,
    bool cover,
    bool firstFrameOnly, {
    required bool background,
  }) {
    final box = _bucket(requested);
    final cacheKey =
        _reusable(key, box, cover, firstFrameOnly) ??
        '$key|${box.width.round()}x${box.height.round()}|$cover|$firstFrameOnly';
    var entry = _entries.remove(cacheKey);
    if (entry == null) {
      final e = entry = _Entry(key, box, cover, firstFrameOnly);
      // Sync: hands the result on at once, like the `.then` chain it replaces
      // (an async completer would wait for another microtask in the decode's zone).
      final done = Completer<Frames>.sync();
      e.future = done.future;
      e.start = () {
        e.start = null;
        _running++;
        _decode(bytes, box, cover, firstFrameOnly ? 1 : maxFrames)
            .then(
              (frames) {
                e.frames = frames;
                if (!e.evicted) _bytes += frames.bytes;
                if (e.evicted && e.users == 0) _disposeLater(frames);
                _evict();
                done.complete(frames);
              },
              onError: (Object err, StackTrace st) {
                _entries.remove(cacheKey);
                done.completeError(err, st);
              },
            )
            .whenComplete(() {
              _running--;
              _pump();
            });
      };
      e.future.catchError(
        (Object _) => Frames._(const [], const [Duration.zero], 0),
      );
      if (background) {
        _background.add(e);
      } else if (firstFrameOnly) {
        // A still (e.g. a pack's tab) is one cheap frame: don't let it wait
        // behind whole animations.
        _visible.addFirst(e);
      } else {
        _visible.add(e);
      }
    } else if (!background &&
        entry.start != null &&
        _background.remove(entry)) {
      // Wanted on screen now: ahead of the background work.
      _visible.add(entry);
    }
    _entries[cacheKey] = entry;
    _pump();
    return entry;
  }

  void _pump() {
    while (_running < maxDecodes && _visible.isNotEmpty) {
      _visible.removeFirst().start?.call();
    }
    if (_running == 0 && _background.isNotEmpty) {
      _background.removeFirst().start?.call();
    }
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
  _Entry(this.key, this.box, this.cover, this.firstFrameOnly);

  final String key;
  final Size box;
  final bool cover;
  final bool firstFrameOnly;

  /// Decoded at the image's own size (smaller than the box, never scaled up):
  /// serves any larger box as well.
  bool get atFullSize {
    final f = frames;
    if (f == null || f.images.isEmpty) return false;
    final i = f.images.first;
    return i.width < box.width - 1 && i.height < box.height - 1;
  }

  late Future<Frames> future;

  /// Starts decoding; `null` once started.
  void Function()? start;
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
  State<AnimatedFrames> createState() => AnimatedFramesState();
}

class AnimatedFramesState extends State<AnimatedFrames> {
  final _frame = ValueNotifier<int>(0);
  Timer? _next;
  ValueListenable<TickerModeData>? _tickerMode;

  /// The frame on screen (for tests).
  @visibleForTesting
  int get frame => _frame.value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Pause like tickers do when the subtree is hidden (route covered, etc.).
    final mode = TickerMode.getValuesNotifier(context);
    if (!identical(mode, _tickerMode)) {
      _tickerMode?.removeListener(_schedule);
      _tickerMode = mode..addListener(_schedule);
      _schedule();
    }
  }

  @override
  void didUpdateWidget(AnimatedFrames oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.frames, widget.frames)) {
      _frame.value = 0;
      _schedule();
    }
  }

  /// One timer per frame change, instead of a ticker that wakes up every vsync:
  /// a 10 fps sticker now costs 10 callbacks a second, not 60–120, and the engine
  /// only draws when a frame actually changes.
  void _schedule() {
    _next?.cancel();
    _next = null;
    final f = widget.frames;
    if (f.images.length < 2 || !(_tickerMode?.value.enabled ?? true)) return;
    final i = _frame.value.clamp(0, f.images.length - 1);
    final shownFor = f.ends[i] - (i == 0 ? Duration.zero : f.ends[i - 1]);
    _next = Timer(shownFor, () {
      if (!mounted) return;
      _frame.value = (i + 1) % f.images.length;
      _schedule();
    });
  }

  @override
  void dispose() {
    _next?.cancel();
    _tickerMode?.removeListener(_schedule);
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
