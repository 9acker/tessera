import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// A crop and turn of a photo, as chosen in [PhotoEditorScreen].
@immutable
class PhotoEdit {
  const PhotoEdit({this.quarterTurns = 0, this.crop = full});

  static const full = Rect.fromLTWH(0, 0, 1, 1);

  /// Clockwise, applied to the upright photo before cropping.
  final int quarterTurns;

  /// The kept area as fractions (0..1) of the turned photo.
  final Rect crop;

  bool get isNone => quarterTurns % 4 == 0 && _same(crop, full);

  @override
  bool operator ==(Object other) =>
      other is PhotoEdit &&
      other.quarterTurns % 4 == quarterTurns % 4 &&
      _same(other.crop, crop);

  @override
  int get hashCode => Object.hash(quarterTurns % 4, crop);

  static bool _same(Rect a, Rect b) =>
      (a.left - b.left).abs() < 1e-4 &&
      (a.top - b.top).abs() < 1e-4 &&
      (a.right - b.right).abs() < 1e-4 &&
      (a.bottom - b.bottom).abs() < 1e-4;
}

/// Opens the editor for the photo at [path]; the chosen edit, or null if the
/// user cancelled.
Future<PhotoEdit?> editPhoto(
  BuildContext context,
  String path, {
  PhotoEdit initial = const PhotoEdit(),
}) => Navigator.of(context).push<PhotoEdit>(
  MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => PhotoEditorScreen(path: path, initial: initial),
  ),
);

/// Aspect ratios offered for the crop; null is free.
enum _Ratio {
  free('Free', null),
  original('Original', 0),
  square('Square', 1),
  fourThree('4:3', 4 / 3),
  sixteenNine('16:9', 16 / 9);

  const _Ratio(this.label, this.value);
  final String label;

  /// Width / height for landscape photos (turned for portrait ones); 0 = the
  /// photo's own.
  final double? value;
}

/// Crops and turns a photo before it's sent. Drag the corners or edges to
/// crop, drag inside to move the frame.
class PhotoEditorScreen extends StatefulWidget {
  const PhotoEditorScreen({
    super.key,
    required this.path,
    this.initial = const PhotoEdit(),
  });

  final String path;
  final PhotoEdit initial;

  @override
  State<PhotoEditorScreen> createState() => _PhotoEditorScreenState();
}

enum _Grip {
  move,
  left,
  top,
  right,
  bottom,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
}

class _PhotoEditorScreenState extends State<PhotoEditorScreen> {
  late final _image = FileImage(File(widget.path));

  /// The upright photo's size in pixels, once known.
  Size? _size;
  Object? _error;
  ImageStream? _stream;
  late final _listener = ImageStreamListener(
    (info, _) {
      if (!mounted) return;
      setState(
        () => _size = Size(
          info.image.width.toDouble(),
          info.image.height.toDouble(),
        ),
      );
      info.dispose();
    },
    onError: (e, _) {
      if (mounted) setState(() => _error = e);
    },
  );

  late int _turns = widget.initial.quarterTurns % 4;
  late Rect _crop = widget.initial.crop;
  _Ratio _ratio = _Ratio.free;

  _Grip? _grip;

  /// Where the photo is drawn (in the stage's coordinates), from the last layout.
  Rect _shown = Rect.zero;

  @override
  void initState() {
    super.initState();
    _stream = _image.resolve(ImageConfiguration.empty)..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  /// The turned photo's size in pixels.
  Size get _turned {
    final s = _size!;
    return _turns.isOdd ? Size(s.height, s.width) : s;
  }

  PhotoEdit get _edit => PhotoEdit(quarterTurns: _turns, crop: _crop);

  /// Width / height of [_ratio] in pixels, null when free.
  double? get _pixelRatio {
    final v = _ratio.value;
    if (v == null) return null;
    final t = _turned;
    if (v == 0) return t.width / t.height;
    return t.width >= t.height ? v : 1 / v;
  }

  void _rotate() {
    setState(() {
      _turns = (_turns + 1) % 4;
      // The frame turns with the photo.
      final c = _crop;
      _crop = Rect.fromLTWH(1 - c.bottom, c.left, c.height, c.width);
      if (_ratio != _Ratio.free) _applyRatio();
    });
  }

  void _setRatio(_Ratio r) {
    setState(() {
      _ratio = r;
      _applyRatio();
    });
  }

  /// The largest frame with the chosen ratio around the current frame's centre.
  void _applyRatio() {
    final r = _pixelRatio;
    if (r == null) return;
    final t = _turned;
    // Normalized width / height that makes `r` in pixels.
    final nr = r * t.height / t.width;
    var w = 1.0, h = w / nr;
    if (h > 1) {
      h = 1;
      w = nr;
    }
    final c = _crop.center;
    final left = _within(c.dx - w / 2, 0, 1 - w);
    final top = _within(c.dy - h / 2, 0, 1 - h);
    _crop = Rect.fromLTWH(left, top, w, h);
  }

  void _reset() => setState(() {
    _turns = 0;
    _crop = PhotoEdit.full;
    _ratio = _Ratio.free;
  });

  // Gestures, in the stage's coordinates; the frame in pixels on screen.

  Rect get _frame => Rect.fromLTRB(
    _shown.left + _crop.left * _shown.width,
    _shown.top + _crop.top * _shown.height,
    _shown.left + _crop.right * _shown.width,
    _shown.top + _crop.bottom * _shown.height,
  );

  static const _reach = 28.0;
  static const _minSide = 48.0;

  _Grip? _gripAt(Offset p) {
    final f = _frame;
    final nearL = (p.dx - f.left).abs() < _reach;
    final nearR = (p.dx - f.right).abs() < _reach;
    final nearT = (p.dy - f.top).abs() < _reach;
    final nearB = (p.dy - f.bottom).abs() < _reach;
    final inX = p.dx > f.left - _reach && p.dx < f.right + _reach;
    final inY = p.dy > f.top - _reach && p.dy < f.bottom + _reach;
    if (nearT && nearL) return _Grip.topLeft;
    if (nearT && nearR) return _Grip.topRight;
    if (nearB && nearL) return _Grip.bottomLeft;
    if (nearB && nearR) return _Grip.bottomRight;
    // With a fixed ratio, the corners keep it; the edges would bend it.
    if (_pixelRatio == null) {
      if (nearL && inY) return _Grip.left;
      if (nearR && inY) return _Grip.right;
      if (nearT && inX) return _Grip.top;
      if (nearB && inX) return _Grip.bottom;
    }
    if (f.contains(p)) return _Grip.move;
    return null;
  }

  /// `clamp` that doesn't throw when the bounds cross (rounding, or a frame
  /// already below the minimum size).
  static double _within(double v, double lo, double hi) =>
      lo > hi ? v.clamp(hi, lo) : v.clamp(lo, hi);

  void _drag(Offset delta) {
    final grip = _grip;
    if (grip == null || _shown.isEmpty) return;
    final b = _shown;
    var f = _frame;
    final minW = math.min(_minSide, b.width),
        minH = math.min(_minSide, b.height);
    if (grip == _Grip.move) {
      final dx = _within(delta.dx, b.left - f.left, b.right - f.right);
      final dy = _within(delta.dy, b.top - f.top, b.bottom - f.bottom);
      f = f.shift(Offset(dx, dy));
    } else {
      var l = f.left, t = f.top, r = f.right, bo = f.bottom;
      final movesL =
          grip == _Grip.left ||
          grip == _Grip.topLeft ||
          grip == _Grip.bottomLeft;
      final movesR =
          grip == _Grip.right ||
          grip == _Grip.topRight ||
          grip == _Grip.bottomRight;
      final movesT =
          grip == _Grip.top || grip == _Grip.topLeft || grip == _Grip.topRight;
      final movesB =
          grip == _Grip.bottom ||
          grip == _Grip.bottomLeft ||
          grip == _Grip.bottomRight;
      if (movesL) l = _within(l + delta.dx, b.left, r - minW);
      if (movesR) r = _within(r + delta.dx, l + minW, b.right);
      if (movesT) t = _within(t + delta.dy, b.top, bo - minH);
      if (movesB) bo = _within(bo + delta.dy, t + minH, b.bottom);
      final ratio = _pixelRatio;
      if (ratio != null) {
        // Screen pixels are proportional to photo pixels: keep w / h = ratio,
        // following the finger's larger move, anchored at the opposite corner.
        var w = r - l, h = bo - t;
        if (delta.dx.abs() >= delta.dy.abs() * ratio) {
          h = w / ratio;
        } else {
          w = h * ratio;
        }
        if (w < minW || h < minH) {
          w = math.max(minW, minH * ratio);
          h = w / ratio;
        }
        // Stay inside the photo.
        final maxW = movesL ? r - b.left : b.right - l;
        final maxH = movesT ? bo - b.top : b.bottom - t;
        if (w > maxW) {
          w = maxW;
          h = w / ratio;
        }
        if (h > maxH) {
          h = maxH;
          w = h * ratio;
        }
        if (movesL) {
          l = r - w;
        } else {
          r = l + w;
        }
        if (movesT) {
          t = bo - h;
        } else {
          bo = t + h;
        }
      }
      f = Rect.fromLTRB(l, t, r, bo);
    }
    setState(
      () => _crop = Rect.fromLTRB(
        ((f.left - b.left) / b.width).clamp(0.0, 1.0),
        ((f.top - b.top) / b.height).clamp(0.0, 1.0),
        ((f.right - b.left) / b.width).clamp(0.0, 1.0),
        ((f.bottom - b.top) / b.height).clamp(0.0, 1.0),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: theme.colorScheme.primary,
        brightness: Brightness.dark,
      ),
    );
    return Theme(
      data: dark,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          leading: const CloseButton(),
          title: const Text('Edit photo'),
          actions: [
            if (!_edit.isNone)
              TextButton(onPressed: _reset, child: const Text('Reset')),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton(
                key: const ValueKey('edit-done'),
                onPressed: _size == null
                    ? null
                    : () => Navigator.of(context).pop(_edit),
                child: const Text('Done'),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(child: _stage()),
              _toolbar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stage() {
    if (_error != null) {
      return const Center(
        child: Text(
          'Could not open the photo',
          style: TextStyle(color: Colors.white70),
        ),
      );
    }
    if (_size == null) return const Center(child: CircularProgressIndicator());
    return LayoutBuilder(
      builder: (context, constraints) {
        const pad = 24.0;
        final area = Size(
          math.max(1, constraints.maxWidth - 2 * pad),
          math.max(1, constraints.maxHeight - 2 * pad),
        );
        final t = _turned;
        final scale = math.min(area.width / t.width, area.height / t.height);
        final shown = Size(t.width * scale, t.height * scale);
        _shown = Rect.fromLTWH(
          (constraints.maxWidth - shown.width) / 2,
          (constraints.maxHeight - shown.height) / 2,
          shown.width,
          shown.height,
        );
        final px =
            (math.max(shown.width, shown.height) *
                    MediaQuery.devicePixelRatioOf(context))
                .ceil();
        return GestureDetector(
          key: const ValueKey('crop-stage'),
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => setState(() => _grip = _gripAt(d.localPosition)),
          onPanUpdate: (d) => _drag(d.delta),
          onPanEnd: (_) => setState(() => _grip = null),
          onPanCancel: () => setState(() => _grip = null),
          child: Stack(
            children: [
              Positioned.fromRect(
                rect: _shown,
                child: RotatedBox(
                  quarterTurns: _turns,
                  child: Image(
                    image: ResizeImage(
                      _image,
                      width: _turns.isOdd ? null : px,
                      height: _turns.isOdd ? px : null,
                      policy: ResizeImagePolicy.fit,
                    ),
                    fit: BoxFit.fill,
                    gaplessPlayback: true,
                  ),
                ),
              ),
              Positioned.fill(
                child: CustomPaint(
                  painter: _CropPainter(frame: _frame, grid: _grip != null),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _toolbar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Rotate',
            icon: const Icon(Icons.rotate_90_degrees_cw_outlined),
            color: Colors.white,
            onPressed: _size == null ? null : _rotate,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final r in _Ratio.values)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: ChoiceChip(
                        label: Text(r.label),
                        selected: _ratio == r,
                        showCheckmark: false,
                        onSelected: _size == null ? null : (_) => _setRatio(r),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter({required this.frame, required this.grid});

  final Rect frame;
  final bool grid;

  @override
  void paint(Canvas canvas, Size size) {
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(frame);
    canvas.drawPath(
      outside,
      Paint()..color = Colors.black.withValues(alpha: 0.6),
    );

    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRect(frame, line);

    if (grid) {
      final thin = Paint()
        ..color = Colors.white.withValues(alpha: 0.5)
        ..strokeWidth = 1;
      for (var i = 1; i < 3; i++) {
        final x = frame.left + frame.width * i / 3;
        final y = frame.top + frame.height * i / 3;
        canvas.drawLine(Offset(x, frame.top), Offset(x, frame.bottom), thin);
        canvas.drawLine(Offset(frame.left, y), Offset(frame.right, y), thin);
      }
    }

    // Corner grips.
    final grip = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final len = math.min(22.0, math.min(frame.width, frame.height) / 3);
    for (final (corner, dx, dy) in [
      (frame.topLeft, 1.0, 1.0),
      (frame.topRight, -1.0, 1.0),
      (frame.bottomLeft, 1.0, -1.0),
      (frame.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawLine(corner, corner + Offset(dx * len, 0), grip);
      canvas.drawLine(corner, corner + Offset(0, dy * len), grip);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) =>
      old.frame != frame || old.grid != grid;
}
