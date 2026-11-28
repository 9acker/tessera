import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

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
  MediaCache(this._load);

  final MediaLoader _load;

  /// Recently used results (or in-flight loads), oldest first.
  final _entries = <String, Future<Uint8List>>{}; // insertion-ordered
  static const _capacity = 300;

  Future<Uint8List> get(String handle, {int? maxSize, bool animated = false}) {
    final key = '$maxSize|$animated|$handle';
    final hit = _entries.remove(key);
    if (hit != null) return _entries[key] = hit;
    final future = _load(handle, maxSize, animated);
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
}

/// An image from Matrix media. Shows [placeholder] while loading and on errors.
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
  });

  final String handle;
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
  Future<Uint8List>? _bytes;
  MediaCache? _cache;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(MxcImage old) {
    super.didUpdateWidget(old);
    if (old.handle != widget.handle || old.maxSize != widget.maxSize) {
      _resolve(force: true);
    }
  }

  void _resolve({bool force = false}) {
    final cache = MediaScope.maybeOf(context);
    if (!force && identical(cache, _cache) && _bytes != null) return;
    _cache = cache;
    _bytes = cache?.get(
      widget.handle,
      maxSize: widget.maxSize,
      animated: widget.animated,
    );
  }

  @override
  Widget build(BuildContext context) {
    final placeholder = SizedBox(
      width: widget.width,
      height: widget.height,
      child: widget.placeholder ?? const SizedBox.shrink(),
    );
    final bytes = _bytes;
    if (bytes == null) return placeholder;
    return FutureBuilder<Uint8List>(
      future: bytes,
      builder: (context, snap) {
        final data = snap.data;
        if (data == null || data.isEmpty) return placeholder;
        return Image.memory(
          data,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          gaplessPlayback: true,
          semanticLabel: widget.semanticLabel,
          errorBuilder: (_, _, _) => placeholder,
        );
      },
    );
  }
}
