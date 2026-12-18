import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';
import '../state/media_player.dart';
import 'data_saver.dart';
import 'media_players.dart';
import 'mxc_image.dart';

/// The chat's photos, oldest first, for paging through them in the image
/// viewer. Put above the timeline by the chat view.
class ChatImages extends InheritedWidget {
  const ChatImages({super.key, required this.images, required super.child});

  final List<ChatMessage> Function() images;

  static List<ChatMessage> Function()? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ChatImages>()?.images;

  @override
  bool updateShouldNotify(ChatImages oldWidget) => false;
}

/// Full-screen photo [m], zoomed by pinch, double tap/click, Ctrl+wheel, the
/// zoom buttons or +/−/0; the chat's other photos are a swipe, a mouse wheel
/// turn or an arrow key away. Loads originals, not
/// thumbnails (a big one on mobile data only if the user agrees; else the
/// largest thumbnail).
Future<void> openImageViewer(BuildContext context, ChatMessage m) async {
  if (m.media == null) return;
  final navigator = Navigator.of(context);
  final all = ChatImages.maybeOf(context)?.call() ?? const [];
  final images = all.where((i) => i.media != null).toList();
  var index = images.indexWhere((i) => i.key == m.key);
  if (index < 0) {
    images
      ..clear()
      ..add(m);
    index = 0;
  }
  final original = await allowOnMobileData(
    context,
    bytes: m.size?.toInt(),
    sending: false,
    name: m.text,
  );
  final onMobileData = await NetworkPlatform.onMobileData();
  navigator.push(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black,
      pageBuilder: (context, _, _) => _ImageViewer(
        images: images,
        initial: index,
        // The tapped photo as agreed; others in full only if that needs no
        // asking (asking while flipping through would be a nuisance).
        original: (i) =>
            i.key == m.key ? original : _originalUnasked(i, onMobileData),
      ),
      transitionsBuilder: (context, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

bool _originalUnasked(ChatMessage m, bool onMobileData) =>
    !onMobileData || (m.size?.toInt() ?? 0) < largeOnMobileData;

class _ImageViewer extends StatefulWidget {
  const _ImageViewer({
    required this.images,
    required this.initial,
    required this.original,
  });

  final List<ChatMessage> images;
  final int initial;
  final bool Function(ChatMessage) original;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer>
    with SingleTickerProviderStateMixin {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  /// Each page's zoom and pan, made when the page is first shown.
  final _transforms = <int, TransformationController>{};

  /// Animates the current page's zoom (double tap, buttons, keys).
  late final _zoom = AnimationController(vsync: this, duration: _turn);
  Animation<Matrix4>? _zoomAnimation;

  /// Size of the area the photos are shown in.
  Size _viewport = Size.zero;

  /// Zoomed in: dragging pans the photo instead of turning the page.
  bool _zoomed = false;

  /// Fingers on the screen: with two or more it's a pinch, so the pages stay
  /// put (otherwise a pinch that starts a little sideways turns the page).
  int _pointers = 0;

  static const _maxScale = 6.0;
  static const _doubleTapScale = 2.5;

  /// Last page turn by mouse wheel: one notch turns one page, however many
  /// scroll events it sends.
  DateTime _lastWheel = DateTime(0);

  static const _turn = Duration(milliseconds: 220);

  @override
  void initState() {
    super.initState();
    _zoom.addListener(() {
      final a = _zoomAnimation;
      if (a != null) _transformOf(_index).value = a.value;
    });
  }

  @override
  void dispose() {
    _zoom.dispose();
    for (final t in _transforms.values) {
      t.dispose();
    }
    _pages.dispose();
    super.dispose();
  }

  TransformationController _transformOf(int i) =>
      _transforms.putIfAbsent(i, () {
        final t = TransformationController();
        t.addListener(() {
          if (i != _index) return;
          final zoomed = t.value.getMaxScaleOnAxis() > 1.01;
          if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
        });
        return t;
      });

  void _animateZoom(Matrix4 target) {
    _zoomAnimation = Matrix4Tween(
      begin: _transformOf(_index).value,
      end: target,
    ).animate(CurvedAnimation(parent: _zoom, curve: Curves.easeOutCubic));
    _zoom.forward(from: 0);
  }

  /// Zoom to [scale] (1 = whole photo) keeping the photo point under [focus]
  /// (a point in the viewport; its centre if null) where it is, as far as the
  /// photo's edges allow.
  void _zoomTo(double scale, [Offset? focus]) {
    final s = scale.clamp(1.0, _maxScale);
    if (s <= 1.0) return _animateZoom(Matrix4.identity());
    final t = _transformOf(_index);
    final at = focus ?? _viewport.center(Offset.zero);
    final scene = t.toScene(at);
    final w = _viewport.width, h = _viewport.height;
    final dx = (at.dx - scene.dx * s).clamp(w - w * s, 0.0);
    final dy = (at.dy - scene.dy * s).clamp(h - h * s, 0.0);
    _animateZoom(
      Matrix4.identity()
        ..translateByDouble(dx, dy, 0, 1)
        ..scaleByDouble(s, s, 1, 1),
    );
  }

  void _zoomBy(double factor) =>
      _zoomTo(_transformOf(_index).value.getMaxScaleOnAxis() * factor);

  void _pointerGone(PointerEvent e) {
    if (e.kind != PointerDeviceKind.touch || _pointers == 0) return;
    setState(() => _pointers--);
  }

  /// A new photo starts whole; the one left behind too, for coming back.
  void _pageChanged(int i) {
    _zoom.stop();
    _zoomAnimation = null;
    _transforms[_index]?.value = Matrix4.identity();
    setState(() {
      _index = i;
      _zoomed = false;
    });
  }

  /// Double tap/click: in at [at], or back to the whole photo.
  void _toggleZoom(Offset at) =>
      _zoomTo(_zoomed ? 1 : _doubleTapScale, _zoomed ? null : at);

  void _go(int delta) {
    final target = _index + delta;
    if (target < 0 || target >= widget.images.length) return;
    _pages.animateToPage(target, duration: _turn, curve: Curves.easeOutCubic);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.pageUp:
        _go(-1);
      case LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.pageDown:
        _go(1);
      case LogicalKeyboardKey.equal ||
          LogicalKeyboardKey.add ||
          LogicalKeyboardKey.numpadAdd:
        _zoomBy(1.5);
      case LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract:
        _zoomBy(1 / 1.5);
      case LogicalKeyboardKey.digit0 || LogicalKeyboardKey.numpad0:
        _zoomTo(1);
      case LogicalKeyboardKey.escape when event is KeyDownEvent:
        Navigator.of(context).maybePop();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Mouse wheel: down/right = next photo, up/left = previous; with Ctrl, or
  /// once zoomed in, it zooms (left to the [InteractiveViewer]).
  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (_zoomed || HardwareKeyboard.instance.isControlPressed) return;
    final d = event.scrollDelta.dy != 0
        ? event.scrollDelta.dy
        : event.scrollDelta.dx;
    if (d == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final now = DateTime.now();
      if (now.difference(_lastWheel) < _turn) return;
      _lastWheel = now;
      _go(d > 0 ? 1 : -1);
    });
  }

  @override
  Widget build(BuildContext context) {
    final images = widget.images;
    final m = images[_index];
    final buttons = switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => false,
      _ => true,
    };
    // Own messenger: the route is see-through, so the chat's messenger would
    // show snackbars twice (here and under it).
    return ScaffoldMessenger(
      child: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            foregroundColor: Colors.white,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(m.text, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (images.length > 1)
                  Text(
                    '${_index + 1} / ${images.length}',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: Colors.white70),
                  ),
              ],
            ),
            actions: [
              if (buttons) ...[
                IconButton(
                  tooltip: 'Zoom out',
                  onPressed: _zoomed ? () => _zoomBy(1 / 1.5) : null,
                  icon: const Icon(Icons.zoom_out),
                ),
                IconButton(
                  tooltip: 'Zoom in',
                  onPressed: () => _zoomBy(1.5),
                  icon: const Icon(Icons.zoom_in),
                ),
              ],
              SaveMediaButton(key: ValueKey(m.key), message: m),
            ],
          ),
          body: Stack(
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  _viewport = constraints.biggest;
                  return Listener(
                    onPointerDown: (e) {
                      if (e.kind != PointerDeviceKind.touch) return;
                      setState(() => _pointers++);
                    },
                    onPointerUp: _pointerGone,
                    onPointerCancel: _pointerGone,
                    child: PageView.builder(
                      controller: _pages,
                      physics: _zoomed || _pointers > 1
                          ? const NeverScrollableScrollPhysics()
                          : null,
                      itemCount: images.length,
                      onPageChanged: _pageChanged,
                      itemBuilder: (context, i) => _Photo(
                        key: ValueKey(images[i].key),
                        message: images[i],
                        original: widget.original(images[i]),
                        transform: _transformOf(i),
                        maxScale: _maxScale,
                        onWheel: _onWheel,
                        onDoubleTap: _toggleZoom,
                      ),
                    ),
                  );
                },
              ),
              if (buttons && _index > 0)
                _Arrow(
                  alignment: Alignment.centerLeft,
                  icon: Icons.chevron_left,
                  tooltip: 'Previous',
                  onPressed: () => _go(-1),
                ),
              if (buttons && _index < images.length - 1)
                _Arrow(
                  alignment: Alignment.centerRight,
                  icon: Icons.chevron_right,
                  tooltip: 'Next',
                  onPressed: () => _go(1),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Arrow extends StatelessWidget {
  const _Arrow({
    required this.alignment,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final Alignment alignment;
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Align(
    alignment: alignment,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: IconButton.filledTonal(
        tooltip: tooltip,
        style: IconButton.styleFrom(
          backgroundColor: Colors.black45,
          foregroundColor: Colors.white,
        ),
        iconSize: 32,
        onPressed: onPressed,
        icon: Icon(icon),
      ),
    ),
  );
}

/// One page: a zoomable photo; its zoom lives in [transform], owned by the
/// viewer (for its buttons and keys).
class _Photo extends StatelessWidget {
  const _Photo({
    super.key,
    required this.message,
    required this.original,
    required this.transform,
    required this.maxScale,
    required this.onWheel,
    required this.onDoubleTap,
  });

  final ChatMessage message;
  final bool original;
  final TransformationController transform;
  final double maxScale;
  final void Function(PointerSignalEvent) onWheel;

  /// Where the second tap went down, in the page's (= viewport's) coordinates.
  final void Function(Offset at) onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final media = m.media!;
    final handle = original ? media : (m.thumbnail ?? media);
    return GestureDetector(
      onDoubleTapDown: (d) => onDoubleTap(d.localPosition),
      child: InteractiveViewer(
        transformationController: transform,
        maxScale: maxScale,
        // Inside the viewer, so the wheel reaches this first and can turn the
        // page before the viewer zooms.
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerSignal: onWheel,
          child: Center(
            child: MxcImage(
              handle: handle,
              maxSize: original ? null : 800,
              fit: BoxFit.contain,
              semanticLabel: m.text,
              placeholder: const Center(child: CircularProgressIndicator()),
            ),
          ),
        ),
      ),
    );
  }
}
