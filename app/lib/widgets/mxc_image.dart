import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'animated_frames.dart';

/// Whether [b] is a JPEG (which can't be transparent).
bool isJpeg(Uint8List b) => b.length > 2 && b[0] == 0xFF && b[1] == 0xD8;

/// The frame-cache key for media [handle] loaded at [maxSize] (`null`: original).
String mediaFramesKey(String handle, int? maxSize) =>
    '$handle|${maxSize ?? 'original'}';

/// Loads media bytes by handle; `maxSize` asks for a thumbnail.
typedef MediaLoader = Future<Uint8List> Function(
  String handle,
  int? maxSize,
  bool animated,
);

/// Makes media loading available below it, with a small in-memory cache on top of
/// the Rust store's disk cache.
class MediaScope extends InheritedWidget {
  /// Create [cache] once (e.g. in a State) so rebuilds keep it.
  const MediaScope({super.key, required this.cache, required super.child});

  final MediaCache cache;

  static MediaCache? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MediaScope>()?.cache;

  @override
  bool updateShouldNotify(MediaScope old) => old.cache != cache;
}

class MediaCache {
  MediaCache(this._load, {this.maxAnimatedLoads = 4});

  final MediaLoader _load;

  /// Decoded frames of small animations (see [FrameCache]).
  final frames = FrameCache();

  /// Animated images are often the full original (~1 MB). Loading a few at a time,
  /// in request order, makes the first ones (the visible rows) finish quickly
  /// instead of all sharing the bandwidth and finishing together much later.
  final int maxAnimatedLoads;
  int _animatedRunning = 0;
  final _animatedQueue = Queue<void Function()>();

  /// Recently used results (or in-flight loads), oldest first.
  final _entries = <String, Future<Uint8List>>{}; // insertion-ordered
  static const _capacity = 300;

  /// Whether [get] would answer from memory right away.
  bool has(String handle, {int? maxSize, bool animated = false}) =>
      _entries.containsKey(_key(handle, maxSize, animated));

  static String _key(String handle, int? maxSize, bool animated) =>
      '$maxSize|$animated|$handle';

  Future<Uint8List> get(String handle, {int? maxSize, bool animated = false}) {
    final key = _key(handle, maxSize, animated);
    final hit = _entries.remove(key);
    if (hit != null) return _entries[key] = hit;
    final future = animated
        ? _queued(() => _load(handle, maxSize, true))
        : _load(handle, maxSize, false);
    // Failed loads are not cached, so they are retried next time.
    future.catchError((Object _) {
      _entries.remove(key);
      return Uint8List(0);
    });
    _entries[key] = future;
    while (_entries.length > _capacity) {
      _entries.remove(_entries.keys.first);
    }
    return future;
  }

  Future<Uint8List> _queued(Future<Uint8List> Function() load) {
    final done = Completer<Uint8List>();
    void run() {
      _animatedRunning++;
      load().then(done.complete, onError: done.completeError).whenComplete(() {
        _animatedRunning--;
        if (_animatedQueue.isNotEmpty) _animatedQueue.removeFirst()();
      });
    }

    if (_animatedRunning < maxAnimatedLoads) {
      run();
    } else {
      _animatedQueue.add(run);
    }
    return done.future;
  }
}

/// An image from Matrix media. Shows [placeholder] while loading and on errors.
///
/// Animated images first show a still thumbnail (small, quick) and switch to the
/// animation once it has loaded. Images are decoded at their display size, which
/// keeps big animations cheap to play.
class MxcImage extends StatefulWidget {
  const MxcImage({
    super.key,
    required this.handle,
    this.maxSize,
    this.animated = false,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.placeholder,
    this.semanticLabel,
    this.transparent = false,
  });

  final String handle;

  /// The image may have transparent areas (stickers, emoji). Servers often make
  /// JPEG thumbnails, which turn those black; such thumbnails are skipped.
  final bool transparent;
  final int? maxSize;
  final bool animated;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Widget? placeholder;
  final String? semanticLabel;

  @override
  State<MxcImage> createState() => _MxcImageState();
}

class _MxcImageState extends State<MxcImage> {
  /// Animations up to this size (logical px) play from pre-decoded frames.
  static const _maxFramesBox = 512.0;

  MediaCache? _cache;
  Uint8List? _still;
  Uint8List? _animated;
  Frames? _frames;
  FrameTicket? _ticket;
  int _generation = 0;

  @override
  void dispose() {
    _dropFrames();
    super.dispose();
  }

  /// Lets go of the frames; the cache frees them after the next frame if unused.
  void _dropFrames() {
    _ticket?.release();
    _ticket = null;
    _frames = null;
  }

  /// Device-pixel box to decode frames for, if this image is small enough.
  Size? _framesBox() {
    final w = widget.width, h = widget.height;
    if (w == null || h == null) return null;
    if (w > _maxFramesBox || h > _maxFramesBox) return null;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Size(w * dpr, h * dpr);
  }

  void _decodeFrames(
    Uint8List bytes,
    int gen, {
    bool firstFrameOnly = false,
    bool original = false,
  }) {
    final cache = _cache, box = _framesBox();
    if (cache == null || box == null) return;
    _dropFrames();
    final key = mediaFramesKey(widget.handle, original ? null : widget.maxSize);
    final ticket = _ticket = cache.frames.acquire(
      key,
      bytes,
      box: box,
      cover: widget.fit == BoxFit.cover,
      firstFrameOnly: firstFrameOnly,
    );
    ticket.frames.then((f) {
      final current =
          mounted && gen == _generation && identical(ticket, _ticket);
      if (!current || f.images.isEmpty) return;
      setState(() => _frames = f);
    }, onError: (Object _) {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cache = MediaScope.maybeOf(context);
    if (!identical(cache, _cache)) {
      _cache = cache;
      _load();
    }
  }

  @override
  void didUpdateWidget(MxcImage old) {
    super.didUpdateWidget(old);
    if (old.handle != widget.handle ||
        old.maxSize != widget.maxSize ||
        old.animated != widget.animated) {
      _load();
    }
  }

  void _load() {
    final cache = _cache;
    final gen = ++_generation;
    _still = _animated = null;
    _dropFrames();
    if (cache == null) return;
    final handle = widget.handle, size = widget.maxSize;

    void take(Future<Uint8List> f, {required bool animated}) {
      f.then(
        (bytes) {
          if (!mounted || gen != _generation || bytes.isEmpty) return;
          if (!animated && widget.transparent && isJpeg(bytes)) {
            // A JPEG thumbnail would show black where the image is transparent.
            // Animations replace it soon anyway; a still image uses the
            // original's first frame instead.
            if (!widget.animated) {
              _loadOriginal(cache, handle, gen, firstFrameOnly: true);
            }
            return;
          }
          if (animated && widget.transparent && isJpeg(bytes)) {
            // Servers answer "animated thumbnail" with a plain (JPEG) thumbnail
            // for images that don't move: use the original to keep transparency.
            _loadOriginal(cache, handle, gen, firstFrameOnly: false);
            return;
          }
          setState(() => animated ? _animated = bytes : _still = bytes);
          if (animated) _decodeFrames(bytes, gen);
        },
        onError: (Object _) {
          if (!mounted || gen != _generation) return;
          // A failed animation leaves the still thumbnail if there is one;
          // otherwise the placeholder stays.
        },
      );
    }

    if (widget.animated) {
      // Already have the animation in memory: skip the still step.
      if (!cache.has(handle, maxSize: size, animated: true) && size != null) {
        take(cache.get(handle, maxSize: size), animated: false);
      }
      take(cache.get(handle, maxSize: size, animated: true), animated: true);
    } else {
      take(cache.get(handle, maxSize: size), animated: false);
    }
  }

  /// The original file instead of a (JPEG) thumbnail; [firstFrameOnly] for
  /// still-only places like the pack bar.
  void _loadOriginal(
    MediaCache cache,
    String handle,
    int gen, {
    required bool firstFrameOnly,
  }) {
    cache.get(handle).then((bytes) {
      if (!mounted || gen != _generation || bytes.isEmpty) return;
      if (_framesBox() != null) {
        _decodeFrames(
          bytes,
          gen,
          firstFrameOnly: firstFrameOnly,
          original: true,
        );
      } else {
        setState(() => firstFrameOnly ? _still = bytes : _animated = bytes);
      }
    }, onError: (Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final placeholder = SizedBox(
      width: widget.width,
      height: widget.height,
      child: widget.placeholder ?? const SizedBox.shrink(),
    );
    final frames = _frames;
    if (frames != null) {
      return Semantics(
        image: true,
        label: widget.semanticLabel,
        excludeSemantics: true,
        child: SizedBox(
          width: widget.width,
          height: widget.height,
          child: AnimatedFrames(frames: frames, fit: widget.fit),
        ),
      );
    }
    // Small animations keep showing the still while their frames decode;
    // big ones (no frame cache) play through `Image`.
    final small = widget.animated && _framesBox() != null;
    final bytes = small ? (_still ?? _animated) : (_animated ?? _still);
    if (bytes == null) return placeholder;

    // Decode at display size: a 1 MB animation shown at 100 px needn't be decoded
    // at 1000 px for every frame.
    final dpr = MediaQuery.devicePixelRatioOf(context);
    int? px(double? logical) =>
        logical == null || logical.isInfinite ? null : (logical * dpr).ceil();
    final w = px(widget.width), h = px(widget.height);
    ImageProvider provider = MemoryImage(bytes);
    if (w != null || h != null) {
      // `contain` fits inside the box; `cover` may need up to twice the box on the
      // longer side (for images up to 2:1 that are wider or taller than the box).
      final cover = widget.fit == BoxFit.cover;
      final side =
          [w ?? 0, h ?? 0].reduce((a, b) => a > b ? a : b) * (cover ? 2 : 1);
      provider = ResizeImage(
        provider,
        width: cover ? side : w,
        height: cover ? side : h,
        policy: ResizeImagePolicy.fit,
        allowUpscaling: false,
      );
    }
    // The label sits outside the image: `Image` rebuilds on every animation frame,
    // and a label inside it made the accessibility tree update every frame too.
    return Semantics(
      image: true,
      label: widget.semanticLabel,
      excludeSemantics: true,
      child: Image(
        image: provider,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}
