import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/widgets/animated_frames.dart';

/// An animated GIF of [size]×[size] with [frames] frames (solid colours).
Uint8List gif(int size, int frames) {
  final b = <int>[
    ...'GIF89a'.codeUnits,
    size & 0xFF,
    size >> 8,
    size & 0xFF,
    size >> 8,
    0x80,
    0,
    0,
    0,
    0,
    0,
    255,
    255,
    255,
    0x21,
    0xFF,
    0x0B,
    ...'NETSCAPE2.0'.codeUnits,
    3,
    1,
    0,
    0,
    0,
  ];
  for (var f = 0; f < frames; f++) {
    b.addAll([0x21, 0xF9, 4, 0, 4, 0, 0, 0]);
    b.addAll([
      0x2C,
      0,
      0,
      0,
      0,
      size & 0xFF,
      size >> 8,
      size & 0xFF,
      size >> 8,
      0,
    ]);
    // LZW, min code size 2: clear, then colour (f odd ? 1 : 0) for every pixel, end.
    final bits = <int>[];
    void emit(int code, int width) {
      for (var i = 0; i < width; i++) {
        bits.add((code >> i) & 1);
      }
    }

    // Keep codes at width 3: a clear code every 2 pixels stops the table from
    // reaching 8 entries (after the 3rd code it would, and widths grow to 4).
    for (var p = 0; p < size * size; p++) {
      if (p % 2 == 0) emit(4, 3);
      emit(f.isOdd ? 1 : 0, 3);
    }
    emit(5, 3);
    final data = <int>[];
    for (var i = 0; i < bits.length; i += 8) {
      var byte = 0;
      for (var j = 0; j < 8 && i + j < bits.length; j++) {
        byte |= bits[i + j] << j;
      }
      data.add(byte);
    }
    b.add(2);
    for (var i = 0; i < data.length; i += 255) {
      final chunk = data.sublist(i, (i + 255).clamp(0, data.length));
      b.add(chunk.length);
      b.addAll(chunk);
    }
    b.add(0);
  }
  b.add(0x3B);
  return Uint8List.fromList(b);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('many animations decode and play on the real engine', (
    tester,
  ) async {
    final cache = FrameCache();
    final bytes = gif(96, 24);
    final all = await Future.wait([
      for (var i = 0; i < 120; i++)
        cache.acquire('s$i', bytes, box: const Size(104, 104)).frames,
    ]);
    expect(all.every((f) => f.images.length == 24), isTrue);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Wrap(
          children: [
            for (final f in all.take(40))
              SizedBox(width: 48, height: 48, child: AnimatedFrames(frames: f)),
          ],
        ),
      ),
    );
    final end = DateTime.now().add(const Duration(seconds: 2));
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  });

  testWidgets('constant eviction while playing never paints freed frames', (
    tester,
  ) async {
    final cache = FrameCache(budgetBytes: 1 << 20); // ~1 MB: always trimming
    final bytes = gif(96, 24);
    var round = 0;
    final tickets = <FrameTicket>[];
    List<Frames> shown = [];
    Future<void> swap() async {
      final next = [
        for (var i = 0; i < 40; i++)
          cache.acquire('r$round-$i', bytes, box: const Size(104, 104)),
      ];
      shown = await Future.wait(next.map((t) => t.frames));
      for (final t in tickets) {
        t.release();
      }
      tickets
        ..clear()
        ..addAll(next);
      round++;
    }

    Widget grid() => Directionality(
      textDirection: TextDirection.ltr,
      child: Wrap(
        children: [
          for (final f in shown)
            SizedBox(width: 48, height: 48, child: AnimatedFrames(frames: f)),
        ],
      ),
    );
    for (var r = 0; r < 8; r++) {
      await swap();
      await tester.pumpWidget(grid());
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
    expect(
      shown.every((f) => !f.disposed),
      isTrue,
      reason: 'what is on screen is never freed',
    );
  });
}
