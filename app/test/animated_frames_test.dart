import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/widgets/animated_frames.dart';

/// A 1×1 GIF with one frame per delay; delays are in hundredths of a second.
Uint8List gif(List<int> delays) {
  final b = <int>[
    ...'GIF89a'.codeUnits,
    1, 0, 1, 0, 0x80, 0, 0, // 1×1, global colour table of 2
    0, 0, 0, 255, 255, 255, // black, white
    0x21, 0xFF, 0x0B, ...'NETSCAPE2.0'.codeUnits, 3, 1, 0, 0, 0, // loop forever
  ];
  for (var i = 0; i < delays.length; i++) {
    b.addAll([
      0x21,
      0xF9,
      4,
      0,
      delays[i] & 0xFF,
      delays[i] >> 8,
      0,
      0,
    ]); // delay
    b.addAll([0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0]); // image descriptor 1×1
    b.addAll([2, 2, i.isEven ? 0x44 : 0x4C, 1, 0]); // LZW data: colour 0 or 1
  }
  b.add(0x3B);
  return Uint8List.fromList(b);
}

/// Lets post-frame callbacks (where the cache frees frames) run.
Future<void> nextFrame(WidgetTester tester) => tester.pump();

void main() {
  testWidgets('frames decode once with browser-like delays', (tester) async {
    final cache = FrameCache();
    final t1 = cache.acquire('a', gif([5, 0]), box: const Size(64, 64));
    final frames = (await tester.runAsync(() => t1.frames))!;
    expect(frames.images, hasLength(2));
    // 50 ms, then "0", which browsers (and we) treat as 100 ms.
    expect(frames.ends, [
      const Duration(milliseconds: 50),
      const Duration(milliseconds: 150),
    ]);
    expect(frames.frameAt(Duration.zero), 0);
    expect(frames.frameAt(const Duration(milliseconds: 60)), 1);
    expect(
      frames.frameAt(const Duration(milliseconds: 160)),
      0,
      reason: 'loops',
    );
    expect(
      frames.untilNextFrame(const Duration(milliseconds: 40)),
      const Duration(milliseconds: 10),
    );

    final t2 = cache.acquire('a', gif([5, 0]), box: const Size(64, 64));
    expect(
      identical(await t2.frames, frames),
      isTrue,
      reason: 'decoded once, then shared',
    );
  });

  testWidgets('nothing asked for is freed, not even before it has decoded', (
    tester,
  ) async {
    final cache = FrameCache(budgetBytes: 0); // always over budget
    final shown = cache.acquire('shown', gif([5, 5]), box: const Size(8, 8));
    final pending = cache.acquire(
      'pending',
      gif([5, 5]),
      box: const Size(8, 8),
    );
    final s = (await tester.runAsync(() => shown.frames))!;
    final p = (await tester.runAsync(() => pending.frames))!;
    await nextFrame(tester);
    expect(s.disposed, isFalse, reason: 'shown is in use');
    expect(
      p.disposed,
      isFalse,
      reason: 'its ticket was taken before decoding finished',
    );

    // Released and over budget: freed, but only after the current frame.
    shown.release();
    pending.release();
    expect(
      s.disposed,
      isFalse,
      reason: 'not during the frame that may still paint it',
    );
    await nextFrame(tester);
    expect(s.disposed, isTrue);
    expect(p.disposed, isTrue);
    expect(s.images.first.debugDisposed, isTrue);
  });

  testWidgets('releasing twice is harmless', (tester) async {
    final cache = FrameCache(budgetBytes: 0);
    final t = cache.acquire('x', gif([5, 5]), box: const Size(8, 8));
    final f = (await tester.runAsync(() => t.frames))!;
    t.release();
    t.release();
    await nextFrame(tester);
    expect(f.disposed, isTrue);
    final again = cache.acquire('x', gif([5, 5]), box: const Size(8, 8));
    final g = (await tester.runAsync(() => again.frames))!;
    expect(identical(f, g), isFalse, reason: 'freed frames are decoded anew');
    expect(g.disposed, isFalse);
  });

  testWidgets('plays only while its tickers run', (tester) async {
    final cache = FrameCache();
    final t = cache.acquire('p', gif([5, 5]), box: const Size(16, 16));
    final frames = (await tester.runAsync(() => t.frames))!;
    Widget at(bool on) => TickerMode(
      enabled: on,
      child: SizedBox(
        width: 16,
        height: 16,
        child: AnimatedFrames(frames: frames),
      ),
    );
    await tester.pumpWidget(at(true));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(at(false));
    expect(
      tester.hasRunningAnimations,
      isFalse,
      reason: 'covered routes pause their animations',
    );
  });
}
