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

  testWidgets('advances when a frame is due, and pauses while hidden', (
    tester,
  ) async {
    final cache = FrameCache();
    final t = cache.acquire(
      'p',
      gif([5, 10]),
      box: const Size(16, 16),
    ); // 50 ms, 100 ms
    final frames = (await tester.runAsync(() => t.frames))!;
    Widget at(bool on) => TickerMode(
      enabled: on,
      child: SizedBox(
        width: 16,
        height: 16,
        child: AnimatedFrames(frames: frames),
      ),
    );
    AnimatedFramesState state() =>
        tester.state<AnimatedFramesState>(find.byType(AnimatedFrames));

    await tester.pumpWidget(at(true));
    expect(state().frame, 0);
    await tester.pump(const Duration(milliseconds: 40));
    expect(state().frame, 0, reason: 'frame 0 shows for 50 ms');
    await tester.pump(const Duration(milliseconds: 20));
    expect(state().frame, 1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(state().frame, 0, reason: 'loops');

    await tester.pumpWidget(at(false));
    await tester.pump(const Duration(seconds: 1));
    expect(state().frame, 0, reason: 'hidden: no frame changes');
    expect(
      tester.binding.hasScheduledFrame,
      isFalse,
      reason: 'and no frames drawn for it',
    );

    await tester.pumpWidget(at(true));
    await tester.pump(const Duration(milliseconds: 60));
    expect(state().frame, 1, reason: 'resumes');
  });

  testWidgets('a prefetched animation is reused when it is shown', (
    tester,
  ) async {
    final cache = FrameCache();
    cache.prefetch('w', gif([5, 5]), box: const Size(16, 16));
    final t = cache.acquire('w', gif([5, 5]), box: const Size(16, 16));
    final shown = (await tester.runAsync(() => t.frames))!;
    final again = cache.acquire('w', gif([5, 5]), box: const Size(16, 16));
    expect(
      identical(await again.frames, shown),
      isTrue,
      reason: 'decoded once for both',
    );
  });

  testWidgets(
    'many requests all complete, in order, despite the decode limit',
    (tester) async {
      final cache = FrameCache();
      final order = <int>[];
      // In real time: queued decodes start from completion callbacks, which
      // the test's fake clock wouldn't run while waiting.
      await tester.runAsync(() async {
        final tickets = [
          for (var i = 0; i < 7; i++)
            cache.acquire('m$i', gif([5, 5]), box: const Size(8, 8)),
        ];
        await Future.wait([
          for (final (i, t) in tickets.indexed)
            t.frames.then((_) => order.add(i)),
        ]);
      });
      expect(order, hasLength(7));
      expect(order.first, 0, reason: 'first asked, first started');
    },
  );

  testWidgets('nearby and somewhat smaller boxes share one decode', (
    tester,
  ) async {
    final cache = FrameCache();
    final big = cache.acquire('a', gif([5, 5]), box: const Size(100, 100));
    final nearby = cache.acquire('a', gif([5, 5]), box: const Size(98, 99));
    final smaller = cache.acquire('a', gif([5, 5]), box: const Size(80, 80));
    final tiny = cache.acquire('a', gif([5, 5]), box: const Size(40, 40));
    final f = (await tester.runAsync(() => big.frames))!;
    expect(identical(await nearby.frames, f), isTrue);
    expect(identical(await smaller.frames, f), isTrue);
    final t = (await tester.runAsync(() => tiny.frames))!;
    expect(identical(t, f), isFalse, reason: 'far smaller: its own decode');
  });

  testWidgets('a decode at the image\'s own size serves larger boxes', (
    tester,
  ) async {
    final cache = FrameCache();
    final first = cache.acquire('a', gif([5, 5]), box: const Size(64, 64));
    final f = (await tester.runAsync(() => first.frames))!;
    final larger = cache.acquire('a', gif([5, 5]), box: const Size(400, 400));
    expect(identical(await larger.frames, f), isTrue, reason: '1×1 anyway');
  });

  testWidgets('stills don\'t wait behind animations', (tester) async {
    final done = <String>[];
    // Queued decodes start from completions, which need real async.
    await tester.runAsync(() async {
      final cache = FrameCache();
      final all = <Future<Frames>>[];
      for (var i = 0; i < 8; i++) {
        final t = cache.acquire(
          'anim$i',
          gif([5, 5, 5]),
          box: const Size(8, 8),
        );
        all.add(t.frames.then((f) => f..toString()));
        t.frames.then((_) => done.add('anim$i'));
      }
      final still = cache.acquire(
        'still',
        gif([5, 5, 5]),
        box: const Size(8, 8),
        firstFrameOnly: true,
      );
      still.frames.then((_) => done.add('still'));
      await Future.wait([still.frames, ...all]);
    });
    expect(done.indexOf('still'), lessThan(4));
  });
}
