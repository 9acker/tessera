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

/// Full-screen photo [m] with pinch/scroll zoom; the chat's other photos are a
/// swipe, a mouse wheel turn or an arrow key away. Loads originals, not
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

class _ImageViewerState extends State<_ImageViewer> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  /// Zoomed in: dragging pans the photo instead of turning the page.
  bool _zoomed = false;

  /// Last page turn by mouse wheel: one notch turns one page, however many
  /// scroll events it sends.
  DateTime _lastWheel = DateTime(0);

  static const _turn = Duration(milliseconds: 220);

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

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
      case LogicalKeyboardKey.escape when event is KeyDownEvent:
        Navigator.of(context).maybePop();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Mouse wheel: down/right = next photo, up/left = previous; with Ctrl it
  /// zooms (left to the [InteractiveViewer]).
  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (HardwareKeyboard.instance.isControlPressed) return;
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
            actions: [SaveMediaButton(key: ValueKey(m.key), message: m)],
          ),
          body: Stack(
            children: [
              PageView.builder(
                controller: _pages,
                physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
                itemCount: images.length,
                onPageChanged: (i) => setState(() {
                  _index = i;
                  _zoomed = false;
                }),
                itemBuilder: (context, i) => _Photo(
                  key: ValueKey(images[i].key),
                  message: images[i],
                  original: widget.original(images[i]),
                  onWheel: _onWheel,
                  onZoomed: (z) {
                    if (z != _zoomed) setState(() => _zoomed = z);
                  },
                ),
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

/// One page: a zoomable photo.
class _Photo extends StatefulWidget {
  const _Photo({
    super.key,
    required this.message,
    required this.original,
    required this.onWheel,
    required this.onZoomed,
  });

  final ChatMessage message;
  final bool original;
  final void Function(PointerSignalEvent) onWheel;
  final void Function(bool zoomed) onZoomed;

  @override
  State<_Photo> createState() => _PhotoState();
}

class _PhotoState extends State<_Photo> {
  final _transform = TransformationController();

  @override
  void initState() {
    super.initState();
    _transform.addListener(
      () => widget.onZoomed(_transform.value.getMaxScaleOnAxis() > 1.01),
    );
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final media = m.media!;
    final handle = widget.original ? media : (m.thumbnail ?? media);
    return InteractiveViewer(
      transformationController: _transform,
      maxScale: 6,
      // Inside the viewer, so the wheel reaches this first and can turn the
      // page before the viewer zooms.
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: widget.onWheel,
        child: Center(
          child: MxcImage(
            handle: handle,
            maxSize: widget.original ? null : 800,
            fit: BoxFit.contain,
            semanticLabel: m.text,
            placeholder: const Center(child: CircularProgressIndicator()),
          ),
        ),
      ),
    );
  }
}
