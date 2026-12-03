// Renders the screenshots in docs/screenshots/ for the README, with made-up
// people and chats on the fake Rust core. Not part of the normal test run:
//
//   scripts/readme-screenshots
//
// Every picture (avatars, custom emoji, stickers, the photo) is drawn here, so the
// screenshots carry no real data and no third-party art.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/src/rust/api/members.dart';
import 'package:tessera/src/rust/api/security.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/call.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import '../test/fake_rust.dart';

const outDir = '../docs/screenshots';
const me = '@alice:example.org';

/// Serves the drawn pictures by media handle.
class ScreenshotClient extends FakeClient {
  final images = <String, Uint8List>{};

  @override
  String userId() => me;

  @override
  Future<Uint8List> media({
    required String handle,
    int? maxSize,
    required bool animated,
  }) async => images[handle] ?? tinyPng;
}

// ---------------------------------------------------------------- drawing

Future<Uint8List> draw(
  int w,
  int h,
  void Function(Canvas c, Size s) paint,
) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  paint(canvas, Size(w.toDouble(), h.toDouble()));
  final img = await rec.endRecording().toImage(w, h);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

Paint fill(Color c) => Paint()..color = c;
Paint stroke(Color c, double w) => Paint()
  ..color = c
  ..style = PaintingStyle.stroke
  ..strokeWidth = w
  ..strokeCap = StrokeCap.round;

/// A face in a tile, the house style of the "Tiles" pack.
void face(
  Canvas c,
  Size s,
  Color color,
  void Function(Canvas c, double r) features,
) {
  final r = s.width / 2;
  c.translate(r, r);
  c.drawCircle(Offset.zero, r * 0.92, fill(color));
  c.drawCircle(
    Offset(-r * 0.25, -r * 0.3),
    r * 0.35,
    fill(Colors.white.withValues(alpha: 0.18)),
  );
  features(c, r);
}

void dotEyes(Canvas c, double r) {
  c.drawCircle(
    Offset(-r * 0.32, -r * 0.18),
    r * 0.11,
    fill(const Color(0xFF263238)),
  );
  c.drawCircle(
    Offset(r * 0.32, -r * 0.18),
    r * 0.11,
    fill(const Color(0xFF263238)),
  );
}

void smile(Canvas c, double r, {bool open = false}) {
  final rect = Rect.fromCenter(
    center: Offset(0, r * 0.12),
    width: r * 0.9,
    height: r * 0.7,
  );
  if (open) {
    c.drawArc(rect, 0, math.pi, true, fill(const Color(0xFF5D2A2A)));
  } else {
    c.drawArc(
      rect,
      0.2,
      math.pi - 0.4,
      false,
      stroke(const Color(0xFF263238), r * 0.1),
    );
  }
}

Path heart(Offset at, double size) {
  final p = Path();
  final x = at.dx, y = at.dy, s = size;
  p.moveTo(x, y + s * 0.35);
  p.cubicTo(
    x - s * 0.1,
    y - s * 0.1,
    x - s * 0.55,
    y,
    x - s * 0.5,
    y + s * 0.3,
  );
  p.cubicTo(
    x - s * 0.45,
    y + s * 0.6,
    x - s * 0.1,
    y + s * 0.75,
    x,
    y + s * 0.9,
  );
  p.cubicTo(
    x + s * 0.1,
    y + s * 0.75,
    x + s * 0.45,
    y + s * 0.6,
    x + s * 0.5,
    y + s * 0.3,
  );
  p.cubicTo(x + s * 0.55, y, x + s * 0.1, y - s * 0.1, x, y + s * 0.35);
  return p;
}

Future<Map<String, Uint8List>> drawEmoji() async {
  const size = 128;
  return {
    'yay': await draw(
      size,
      size,
      (c, s) => face(c, s, const Color(0xFFFFC83D), (c, r) {
        // Happy closed eyes.
        for (final dx in [-0.32, 0.32]) {
          c.drawArc(
            Rect.fromCenter(
              center: Offset(r * dx, -r * 0.15),
              width: r * 0.32,
              height: r * 0.3,
            ),
            math.pi,
            math.pi,
            false,
            stroke(const Color(0xFF263238), r * 0.09),
          );
        }
        smile(c, r, open: true);
      }),
    ),
    'love': await draw(
      size,
      size,
      (c, s) => face(c, s, const Color(0xFFFFB74D), (c, r) {
        for (final dx in [-0.33, 0.33]) {
          c.drawPath(
            heart(Offset(r * dx, -r * 0.42), r * 0.42),
            fill(const Color(0xFFE53950)),
          );
        }
        smile(c, r);
      }),
    ),
    'cool': await draw(
      size,
      size,
      (c, s) => face(c, s, const Color(0xFF4DB6AC), (c, r) {
        final glass = fill(const Color(0xFF1B1F24));
        c.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(-r * 0.68, -r * 0.38, r * 0.6, r * 0.38),
            Radius.circular(r * 0.12),
          ),
          glass,
        );
        c.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(r * 0.08, -r * 0.38, r * 0.6, r * 0.38),
            Radius.circular(r * 0.12),
          ),
          glass,
        );
        c.drawLine(
          Offset(-r * 0.1, -r * 0.3),
          Offset(r * 0.1, -r * 0.3),
          stroke(const Color(0xFF1B1F24), r * 0.08),
        );
        smile(c, r);
      }),
    ),
    'hmm': await draw(
      size,
      size,
      (c, s) => face(c, s, const Color(0xFF9FA8DA), (c, r) {
        dotEyes(c, r);
        c.drawLine(
          Offset(-r * 0.3, r * 0.38),
          Offset(r * 0.3, r * 0.3),
          stroke(const Color(0xFF263238), r * 0.1),
        );
      }),
    ),
    'party': await draw(
      size,
      size,
      (c, s) => face(c, s, const Color(0xFFF48FB1), (c, r) {
        dotEyes(c, r);
        smile(c, r, open: true);
        final hat = Path()
          ..moveTo(r * 0.1, -r * 0.75)
          ..lineTo(r * 0.75, -r * 0.95)
          ..lineTo(r * 0.55, -r * 0.25)
          ..close();
        c.drawPath(hat, fill(const Color(0xFF7E57C2)));
        c.drawCircle(
          Offset(r * 0.78, -r * 0.97),
          r * 0.1,
          fill(const Color(0xFFFFEB3B)),
        );
      }),
    ),
    'tile_heart': await draw(size, size, (c, s) {
      // A heart laid in small tiles, like the app icon's mosaic.
      final clip = heart(Offset(s.width / 2, s.height * 0.08), s.width * 0.98);
      c.clipPath(clip);
      final rnd = math.Random(4);
      const reds = [
        Color(0xFFE53950),
        Color(0xFFEF5350),
        Color(0xFFD81B60),
        Color(0xFFFF6F7D),
      ];
      const t = 16.0;
      for (var y = 0.0; y < s.height; y += t) {
        for (var x = 0.0; x < s.width; x += t) {
          c.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x + 1, y + 1, t - 2, t - 2),
              const Radius.circular(3),
            ),
            fill(reds[rnd.nextInt(reds.length)]),
          );
        }
      }
    }),
    'ship_it': await draw(size, size, (c, s) {
      c.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(28)),
        fill(const Color(0xFF2E7D6B)),
      );
      final tp = TextPainter(
        text: const TextSpan(
          text: 'SHIP\nIT',
          style: TextStyle(
            fontFamily: 'Roboto',
            fontSize: 40,
            height: 1.0,
            fontWeight: FontWeight.w900,
            color: Colors.white,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: s.width);
      tp.paint(c, Offset((s.width - tp.width) / 2, (s.height - tp.height) / 2));
    }),
    'thumbs': await draw(
      size,
      size,
      (c, s) => face(c, s, const Color(0xFF81C784), (c, r) {
        dotEyes(c, r);
        smile(c, r);
        c.drawCircle(
          Offset(-r * 0.55, r * 0.15),
          r * 0.12,
          fill(const Color(0x55E53950)),
        );
        c.drawCircle(
          Offset(r * 0.55, r * 0.15),
          r * 0.12,
          fill(const Color(0x55E53950)),
        );
      }),
    ),
  };
}

/// A cat, for the stickers.
void cat(Canvas c, Size s, Color fur, {String? sign, bool wave = false}) {
  final w = s.width;
  c.save();
  c.translate(w / 2, s.height * 0.55);
  final r = w * 0.32;
  final dark = const Color(0xFF263238);
  // Ears.
  for (final side in [-1.0, 1.0]) {
    final ear = Path()
      ..moveTo(side * r * 0.95, -r * 0.35)
      ..lineTo(side * r * 0.8, -r * 1.25)
      ..lineTo(side * r * 0.2, -r * 0.85)
      ..close();
    c.drawPath(ear, fill(fur));
    final inner = Path()
      ..moveTo(side * r * 0.82, -r * 0.5)
      ..lineTo(side * r * 0.75, -r * 1.05)
      ..lineTo(side * r * 0.38, -r * 0.82)
      ..close();
    c.drawPath(inner, fill(const Color(0xFFF8BBD0)));
  }
  c.drawOval(
    Rect.fromCenter(center: Offset.zero, width: r * 2.1, height: r * 1.8),
    fill(fur),
  );
  // Eyes, nose, mouth, whiskers.
  for (final side in [-1.0, 1.0]) {
    c.drawOval(
      Rect.fromCenter(
        center: Offset(side * r * 0.4, -r * 0.15),
        width: r * 0.26,
        height: r * 0.34,
      ),
      fill(dark),
    );
    c.drawCircle(
      Offset(side * r * 0.36, -r * 0.22),
      r * 0.06,
      fill(Colors.white),
    );
    for (final dy in [0.1, 0.25]) {
      c.drawLine(
        Offset(side * r * 0.55, r * dy),
        Offset(side * r * 1.25, r * (dy * 1.6 - 0.05)),
        stroke(dark.withValues(alpha: 0.6), r * 0.03),
      );
    }
  }
  final nose = Path()
    ..moveTo(-r * 0.1, r * 0.08)
    ..lineTo(r * 0.1, r * 0.08)
    ..lineTo(0, r * 0.2)
    ..close();
  c.drawPath(nose, fill(const Color(0xFFE57373)));
  c.drawArc(
    Rect.fromCenter(
      center: Offset(-r * 0.1, r * 0.25),
      width: r * 0.2,
      height: r * 0.2,
    ),
    0,
    math.pi,
    false,
    stroke(dark, r * 0.04),
  );
  c.drawArc(
    Rect.fromCenter(
      center: Offset(r * 0.1, r * 0.25),
      width: r * 0.2,
      height: r * 0.2,
    ),
    0,
    math.pi,
    false,
    stroke(dark, r * 0.04),
  );
  if (wave) {
    c.save();
    c.translate(r * 1.15, r * 0.1);
    c.rotate(-0.5);
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(0, -r * 0.35),
          width: r * 0.42,
          height: r * 0.8,
        ),
        Radius.circular(r * 0.21),
      ),
      fill(fur),
    );
    c.restore();
    for (var i = 0; i < 3; i++) {
      c.drawArc(
        Rect.fromCenter(
          center: Offset(r * 1.35, -r * 0.6),
          width: r * (0.6 + i * 0.3),
          height: r * (0.6 + i * 0.3),
        ),
        -1.2,
        0.8,
        false,
        stroke(dark.withValues(alpha: 0.5), r * 0.04),
      );
    }
  }
  c.restore();
  if (sign != null) {
    final tp = TextPainter(
      text: TextSpan(
        text: sign,
        style: TextStyle(
          fontFamily: 'Roboto',
          fontSize: w * 0.15,
          fontWeight: FontWeight.w900,
          color: Colors.white,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final box = Rect.fromCenter(
      center: Offset(w / 2, s.height * 0.9),
      width: tp.width + w * 0.12,
      height: tp.height + w * 0.04,
    );
    c.drawRRect(
      RRect.fromRectAndRadius(
        box.shift(const Offset(0, 4)),
        const Radius.circular(20),
      ),
      fill(const Color(0x33000000)),
    );
    c.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(20)),
      fill(const Color(0xFF2E7D6B)),
    );
    tp.paint(c, box.center - Offset(tp.width / 2, tp.height / 2));
  }
}

Future<Map<String, Uint8List>> drawStickers() async => {
  'cat_hi': await draw(
    320,
    320,
    (c, s) => cat(c, s, const Color(0xFFFFB74D), sign: 'see you!'),
  ),
  'cat_gg': await draw(
    320,
    320,
    (c, s) => cat(c, s, const Color(0xFF90A4AE), sign: 'gg'),
  ),
  'cat_wow': await draw(
    320,
    320,
    (c, s) => cat(c, s, const Color(0xFFBCAAA4), sign: 'wow'),
  ),
  'cat_zzz': await draw(
    320,
    320,
    (c, s) => cat(c, s, const Color(0xFFFFE082), sign: 'zzz'),
  ),
};

/// A mountain lake at golden hour.
Future<Uint8List> drawPhoto() => draw(960, 540, (c, s) {
  final w = s.width, h = s.height;
  c.drawRect(
    Offset.zero & s,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(0, h * 0.6),
        const [Color(0xFF5B7DB8), Color(0xFFF6B38A), Color(0xFFFFE0A8)],
        const [0, 0.7, 1],
      ),
  );
  c.drawCircle(
    Offset(w * 0.68, h * 0.42),
    h * 0.08,
    fill(const Color(0xFFFFF3D6)),
  );
  void range(List<double> ys, Color color, double base) {
    final p = Path()..moveTo(0, h);
    for (var i = 0; i < ys.length; i++) {
      p.lineTo(w * i / (ys.length - 1), h * ys[i]);
    }
    p
      ..lineTo(w, h)
      ..close();
    c.save();
    c.clipRect(Rect.fromLTWH(0, 0, w, h * base));
    c.drawPath(p, fill(color));
    c.restore();
  }

  range(
    [0.42, 0.3, 0.38, 0.22, 0.34, 0.27, 0.4, 0.33, 0.45],
    const Color(0xFF8A7FA8),
    0.62,
  );
  range(
    [0.55, 0.45, 0.5, 0.4, 0.52, 0.46, 0.56],
    const Color(0xFF4E5D7A),
    0.62,
  );
  range([0.6, 0.56, 0.6, 0.54, 0.6], const Color(0xFF2F4A45), 0.62);
  // Lake with the sky reflected.
  c.drawRect(
    Rect.fromLTWH(0, h * 0.62, w, h * 0.38),
    Paint()
      ..shader = ui.Gradient.linear(Offset(0, h * 0.62), Offset(0, h), const [
        Color(0xFFE7B48E),
        Color(0xFF3E5F8A),
      ]),
  );
  final shine = stroke(const Color(0x66FFF3D6), 3);
  for (var i = 0; i < 9; i++) {
    final y = h * (0.66 + i * 0.03);
    final half = w * (0.05 + i * 0.012);
    c.drawLine(Offset(w * 0.68 - half, y), Offset(w * 0.68 + half, y), shine);
  }
  // Foreground shore and pines.
  c.drawPath(
    Path()
      ..moveTo(0, h)
      ..lineTo(0, h * 0.82)
      ..quadraticBezierTo(w * 0.2, h * 0.78, w * 0.38, h * 0.9)
      ..lineTo(w * 0.42, h)
      ..close(),
    fill(const Color(0xFF1E2E2A)),
  );
  for (final (x, ht) in [
    (0.05, 0.36),
    (0.12, 0.28),
    (0.19, 0.32),
    (0.9, 0.4),
    (0.96, 0.3),
  ]) {
    final base = h * (x > 0.5 ? 0.68 : 0.84);
    final tree = Path()
      ..moveTo(w * x, base - h * ht)
      ..lineTo(w * x - h * 0.06, base)
      ..lineTo(w * x + h * 0.06, base)
      ..close();
    c.drawPath(tree, fill(const Color(0xFF16231F)));
  }
});

/// Group pictures: a few tiles in two colours.
/// A made-up camera picture: someone in a room, drawn as simple shapes.
Future<Uint8List> drawCamera({
  required Color wall,
  required Color floor,
  required Color skin,
  required Color hair,
  required Color shirt,
  double lean = 0,
  bool shelf = false,
}) => draw(480, 640, (c, s) {
  final w = s.width, h = s.height;
  c.drawRect(
    Offset.zero & s,
    Paint()
      ..shader = ui.Gradient.linear(Offset.zero, Offset(0, h), [
        wall,
        Color.lerp(wall, floor, 0.6)!,
      ]),
  );
  if (shelf) {
    // A shelf with books and a plant behind them.
    c.drawRect(
      Rect.fromLTWH(w * 0.05, h * 0.2, w * 0.4, h * 0.02),
      fill(const Color(0xFF8D6E63)),
    );
    final books = [0xFFE57373, 0xFF64B5F6, 0xFFFFD54F, 0xFF81C784];
    for (var i = 0; i < books.length; i++) {
      c.drawRect(
        Rect.fromLTWH(w * (0.08 + i * 0.06), h * 0.12, w * 0.045, h * 0.08),
        fill(Color(books[i])),
      );
    }
    c.drawCircle(
      Offset(w * 0.4, h * 0.16),
      w * 0.05,
      fill(const Color(0xFF66BB6A)),
    );
  } else {
    // A window with daylight.
    final window = Rect.fromLTWH(w * 0.58, h * 0.08, w * 0.34, h * 0.3);
    c.drawRRect(
      RRect.fromRectAndRadius(window, const Radius.circular(8)),
      fill(const Color(0xFFDCEFFB)),
    );
    c.drawRect(
      Rect.fromLTWH(window.center.dx - 3, window.top, 6, window.height),
      fill(const Color(0xFFF5F5F5)),
    );
  }
  final cx = w * (0.5 + lean);
  // Shoulders and body.
  c.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(cx, h * 0.92),
        width: w * 0.78,
        height: h * 0.5,
      ),
      Radius.circular(w * 0.3),
    ),
    fill(shirt),
  );
  // Neck, head, hair.
  c.drawRect(
    Rect.fromCenter(
      center: Offset(cx, h * 0.6),
      width: w * 0.16,
      height: h * 0.1,
    ),
    fill(Color.lerp(skin, Colors.black, 0.08)!),
  );
  c.drawOval(
    Rect.fromCenter(
      center: Offset(cx, h * 0.44),
      width: w * 0.36,
      height: h * 0.32,
    ),
    fill(skin),
  );
  c.drawArc(
    Rect.fromCenter(
      center: Offset(cx, h * 0.41),
      width: w * 0.4,
      height: h * 0.32,
    ),
    math.pi,
    math.pi,
    true,
    fill(hair),
  );
  // Eyes and a smile.
  for (final dx in [-0.07, 0.07]) {
    c.drawCircle(
      Offset(cx + w * dx, h * 0.45),
      w * 0.014,
      fill(const Color(0xFF3E2723)),
    );
  }
  c.drawArc(
    Rect.fromCenter(
      center: Offset(cx, h * 0.5),
      width: w * 0.12,
      height: h * 0.05,
    ),
    0.2,
    math.pi - 0.4,
    false,
    stroke(const Color(0xFF6D4C41), 4),
  );
});

/// The camera pictures of a call (no real video in widget tests).
class ScreenshotCall extends CallMedia {
  ScreenshotCall(this.cameras);
  final Map<String, Uint8List> cameras;

  Widget Function(BuildContext) _camera(String who) =>
      (_) => Image.memory(cameras[who]!, fit: BoxFit.cover);

  @override
  List<CallTile> get tiles => [
    CallTile(id: 'me', userId: me, local: true, video: _camera('alice')),
    CallTile(
      id: 'mia',
      userId: '@mia:example.org',
      speaking: true,
      video: _camera('mia'),
    ),
    CallTile(id: 'ben', userId: '@ben:example.org', video: _camera('ben')),
    const CallTile(id: 'sam', userId: '@sam:example.org', muted: true),
  ];

  @override
  bool get micOn => true;
  @override
  bool get cameraOn => true;
  @override
  bool get screenShareOn => false;
  @override
  Future<void> get lost => Completer<void>().future;
  @override
  Future<void> setMic(bool on) async {}
  @override
  Future<void> setCamera(bool on) async {}
  @override
  Future<void> setScreenShare(bool on, {String? sourceId}) async {}
  @override
  Future<void> disconnect() async {}
}

Future<Uint8List> drawGroupAvatar(Color a, Color b, int seed) =>
    draw(128, 128, (c, s) {
      c.drawRect(Offset.zero & s, fill(a));
      final rnd = math.Random(seed);
      const t = 32.0;
      for (var y = 0.0; y < s.height; y += t) {
        for (var x = 0.0; x < s.width; x += t) {
          final color = Color.lerp(a, b, rnd.nextDouble())!;
          c.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x + 2, y + 2, t - 4, t - 4),
              const Radius.circular(6),
            ),
            fill(color),
          );
        }
      }
    });

// ---------------------------------------------------------------- scene

late FakeRust rust;
late ScreenshotClient client;

String emojiUrl(String code) => 'mxc://example.org/$code';

PackItem item(String code, {bool sticker = false}) => PackItem(
  shortcode: code,
  url: emojiUrl(code),
  description: code,
  emoticon: !sticker,
  sticker: sticker,
);

final tilesPack = ImagePack(
  name: 'Tiles',
  roomId: '!hike:example.org',
  stateKey: 'tiles',
  legacy: false,
  everywhere: true,
  items: [
    for (final e in [
      'yay',
      'love',
      'cool',
      'party',
      'hmm',
      'thumbs',
      'tile_heart',
      'ship_it',
    ])
      item(e),
  ],
);

final catsPack = ImagePack(
  name: 'Cats',
  roomId: '!hike:example.org',
  stateKey: 'cats',
  legacy: false,
  everywhere: true,
  items: [
    for (final e in ['cat_hi', 'cat_gg', 'cat_wow', 'cat_zzz'])
      item(e, sticker: true),
  ],
);

RichSpan emote(String code) =>
    span('', emoteUrl: emojiUrl(code), emoteShortcode: ':$code:');

int minutesAgo(int m) =>
    DateTime.now().subtract(Duration(minutes: m)).millisecondsSinceEpoch;

List<ChatListEntry> chats() => [
  room(
    'Weekend hike',
    id: '!hike:example.org',
    favourite: true,
    avatar: 'mxc://example.org/g-hike',
    lastActivity: minutesAgo(2),
    lastMessage: 'see you there!',
    lastSender: 'Jonas',
  ),
  room(
    'Mia Hoffmann',
    direct: true,
    unread: 2,
    lastActivity: minutesAgo(9),
    lastMessage: 'Did you get the tickets? 🎟️',
  ),
  room(
    'Tessera devs',
    avatar: 'mxc://example.org/g-dev',
    unread: 14,
    mentions: 1,
    lastActivity: minutesAgo(25),
    lastMessage: 'Alice: image packs are merged',
    lastSender: 'Sam',
  ),
  room(
    'Book club',
    avatar: 'mxc://example.org/g-book',
    lastActivity: minutesAgo(70),
    lastMessage: 'Next one: The Left Hand of Darkness',
    lastSender: 'Priya',
  ),
  room(
    'Jonas Weber',
    direct: true,
    lastActivity: minutesAgo(180),
    lastMessage: 'Sticker',
  ),
  room(
    'Flat 3B',
    avatar: 'mxc://example.org/g-flat',
    lastActivity: minutesAgo(60 * 20),
    lastMessage: 'Who took my oat milk',
    lastSender: 'Leo',
  ),
  room(
    'Grandma',
    direct: true,
    lastActivity: minutesAgo(60 * 30),
    lastMessage: 'Photo',
  ),
  room(
    'Climbing gym',
    lowPriority: true,
    unread: 31,
    lastActivity: minutesAgo(40),
    lastMessage: 'Route setting on Thursday',
  ),
  room(
    'Neighbourhood',
    lowPriority: true,
    unread: 5,
    lastActivity: minutesAgo(300),
    lastMessage: 'Lost cat on Elm St.',
  ),
];

List<TimelineRow> hikeRows() {
  final mia = (sender: '@mia:example.org', name: 'Mia');
  final jonas = (sender: '@jonas:example.org', name: 'Jonas');
  return [
    msg(
      r'$2',
      'me!',
      sender: jonas.sender,
      name: jonas.name,
      ts: minutesAgo(38),
      rich: [
        paragraph([span('me! '), emote('yay')]),
      ],
    ),
    msg(
      r'$3',
      'Photo',
      kind: MessageKind.image,
      sender: mia.sender,
      name: mia.name,
      ts: minutesAgo(30),
      media: 'mxc://example.org/photo',
      thumbnail: 'mxc://example.org/photo',
      width: 960,
      height: 540,
      caption: 'the view from last time',
      reactions: [
        const ReactionCount(key: '😍', count: 3, own: false),
        ReactionCount(key: emojiUrl('yay'), count: 2, own: true),
      ],
    ),
    msg(
      r'$4',
      'Count me in',
      own: true,
      ts: minutesAgo(12),
      reply: const ReplyQuote(
        key: r'$3',
        senderName: 'Mia',
        text: 'the view from last time',
      ),
      rich: [
        paragraph([span('Count me in, I\'ll bring snacks '), emote('party')]),
      ],
    ),
    msg(
      r'$5',
      'Sticker',
      kind: MessageKind.sticker,
      sender: jonas.sender,
      name: jonas.name,
      ts: minutesAgo(3),
      media: emojiUrl('cat_hi'),
      width: 320,
      height: 320,
      rich: const [],
    ),
    msg(
      r'$6',
      'love',
      sender: mia.sender,
      name: mia.name,
      ts: minutesAgo(2),
      jumbo: true,
      rich: [
        paragraph([emote('tile_heart'), emote('cool')]),
      ],
      readBy: const [
        Reader(userId: '@jonas:example.org', name: 'Jonas'),
        Reader(userId: '@alice:example.org', name: 'Alice'),
      ],
    ),
  ];
}

Future<void> settle(WidgetTester tester, [int rounds = 4]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }
}

final shotKey = GlobalKey();

Future<void> shoot(WidgetTester tester, String name) async {
  await settle(tester);
  await tester.runAsync(() async {
    final boundary =
        shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(
      pixelRatio: tester.view.devicePixelRatio,
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$outDir/$name.png')..createSync(recursive: true);
    file.writeAsBytesSync(png!.buffer.asUint8List());
  });
}

Future<void> openApp(
  WidgetTester tester,
  Size size,
  double dpr, {
  bool dark = false,
}) async {
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  tester.platformDispatcher.platformBrightnessTestValue = dark
      ? Brightness.dark
      : Brightness.light;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  rust.onRestore = () async => client;
  final session = SessionController(
    dataDir: () async => '/tmp/tessera-screenshots',
  );
  await tester.pumpWidget(
    RepaintBoundary(
      key: shotKey,
      child: TesseraApp(accounts: Accounts.single(session)),
    ),
  );
  await session.restore();
  await settle(tester, 2);
  client.rooms.add(chats());
  await settle(tester, 2);
}

Future<void> openHike(WidgetTester tester) async {
  await tester.tap(find.text('Weekend hike'));
  await settle(tester, 2);
  client.timelines['!hike:example.org']!.reset(hikeRows());
  await settle(tester);
}

Future<void> loadFont(String family, List<String> paths) async {
  final loader = FontLoader(family);
  for (final p in paths) {
    loader.addFont(
      Future.value(ByteData.sublistView(File(p).readAsBytesSync())),
    );
  }
  await loader.load();
}

void main() {
  setUpAll(() async {
    // Fonts as on a phone: Roboto, Material icons, Noto Color Emoji. Tests
    // otherwise draw every glyph as a box.
    final fonts =
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    const emoji =
        '/usr/local/share/fonts/google-noto-color-emoji-fonts/Noto-COLRv1.ttf';
    await loadFont('Roboto', [
      for (final w in ['Regular', 'Italic', 'Medium', 'Bold', 'Black', 'Light'])
        '$fonts/Roboto-$w.ttf',
    ]);
    // Linux's text theme falls back to these families; tests have no fallback
    // otherwise, so emoji would be boxes. Scenes that show emoji run as Linux.
    await loadFont('Ubuntu', [emoji]);
    await loadFont('MaterialIcons', ['$fonts/MaterialIcons-Regular.otf']);
    await loadFont('monospace', [
      '/usr/share/fonts/google-noto-vf/NotoSansMono[wght].ttf',
    ]);
  });

  setUp(() async {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTouch;
    rust = installFakeRust();
    rust.client = client = ScreenshotClient();
    client.packs = [tilesPack, catsPack];
    final images = client.images;
    images.addAll({
      for (final e in (await drawEmoji()).entries) emojiUrl(e.key): e.value,
    });
    images.addAll({
      for (final e in (await drawStickers()).entries) emojiUrl(e.key): e.value,
    });
    images['mxc://example.org/photo'] = await drawPhoto();
    images['mxc://example.org/g-hike'] = await drawGroupAvatar(
      const Color(0xFF2E7D6B),
      const Color(0xFF9CCC65),
      1,
    );
    images['mxc://example.org/g-dev'] = await drawGroupAvatar(
      const Color(0xFF3F51B5),
      const Color(0xFF26C6DA),
      2,
    );
    images['mxc://example.org/g-book'] = await drawGroupAvatar(
      const Color(0xFF8D6E63),
      const Color(0xFFFFB74D),
      3,
    );
    images['mxc://example.org/g-flat'] = await drawGroupAvatar(
      const Color(0xFFD0476B),
      const Color(0xFFFFCDD2),
      4,
    );
  });

  // Real shadows (tests draw a black outline instead), reset before the test
  // framework checks that debug flags are back to normal.
  void scene(
    String name,
    Future<void> Function(WidgetTester) body, {
    bool linux = false,
  }) => testWidgets(name, (tester) async {
    debugDisableShadows = false;
    if (linux) debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await body(tester);
    } finally {
      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }
  });

  scene('desktop', (tester) async {
    await openApp(tester, const Size(1280, 900), 1.5);
    await openHike(tester);
    await shoot(tester, 'desktop');
  }, linux: true);

  scene('phone: chat list', (tester) async {
    await openApp(tester, const Size(390, 844), 2);
    await shoot(tester, 'phone-chats');
  });

  scene('phone: stickers', (tester) async {
    await openApp(tester, const Size(390, 844), 2, dark: true);
    await openHike(tester);
    await tester.tap(find.byTooltip('Emoji and stickers'));
    await settle(tester);
    await tester.tap(find.text('Stickers'));
    await shoot(tester, 'phone-stickers');
  });

  scene('phone: call', (tester) async {
    // Drawing takes real time, which the test's fake clock doesn't give.
    final cameras = await tester.runAsync(
      () async => {
        'alice': await drawCamera(
          wall: const Color(0xFFE8DCC8),
          floor: const Color(0xFFB08968),
          skin: const Color(0xFFF1C7A5),
          hair: const Color(0xFF6D4C41),
          shirt: const Color(0xFF2E7D6B),
          lean: 0.05,
        ),
        'mia': await drawCamera(
          wall: const Color(0xFFCFD8DC),
          floor: const Color(0xFF78909C),
          skin: const Color(0xFF8D5524),
          hair: const Color(0xFF212121),
          shirt: const Color(0xFFD0476B),
          shelf: true,
        ),
        'ben': await drawCamera(
          wall: const Color(0xFFDCE8D5),
          floor: const Color(0xFF8D9F87),
          skin: const Color(0xFFE0AC69),
          hair: const Color(0xFFC9A66B),
          shirt: const Color(0xFF3F51B5),
          lean: -0.06,
        ),
      },
    );
    final media = ScreenshotCall(cameras!);
    client.members = [
      for (final (id, name) in [
        (me, 'Alice'),
        ('@mia:example.org', 'Mia'),
        ('@ben:example.org', 'Ben'),
        ('@sam:example.org', 'Sam'),
      ])
        Member(
          userId: id,
          displayName: name,
          role: Role.member,
          invited: false,
        ),
    ];
    CallPlatform.connect = ({
      required url,
      required token,
      required video,
      keys,
    }) async => media;
    CallPlatform.keepAlive = (on, title, {screen = false}) async {};
    CallPlatform.canShareScreen = () => true;
    await openApp(tester, const Size(390, 844), 2);
    await openHike(tester);
    await tester.tap(find.byKey(const ValueKey('video-call')));
    await settle(tester, 2);
    await shoot(tester, 'phone-call');
    await CallController.current.value?.hangUp();
    await settle(tester);
  });

  // Same screens as on a phone; Linux only for the emoji font (see setUpAll).
  scene('phone: verification', (tester) async {
    client.members = const [
      Member(
        userId: me,
        displayName: 'Alice',
        role: Role.admin,
        invited: false,
      ),
      Member(
        userId: '@mia:example.org',
        displayName: 'Mia',
        role: Role.member,
        invited: false,
      ),
    ];
    await openApp(tester, const Size(390, 844), 2);
    await openHike(tester);
    await tester.tap(find.text('Mia').first);
    await settle(tester);
    await tester.tap(find.text('Verify'));
    await settle(tester);
    client.lastUserVerification!.step(
      VerificationStage.compare,
      emojis: sevenEmoji,
    );
    await shoot(tester, 'phone-verify');
  }, linux: true);
}
