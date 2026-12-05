import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/pack_usage.dart';

ImagePack pack(String name) => ImagePack(
  name: name,
  roomId: '!r',
  stateKey: name,
  legacy: false,
  everywhere: false,
  items: const [],
);

void main() {
  final a = pack('a'), b = pack('b'), c = pack('c'), d = pack('d');

  test(
    'recently used packs first, newest first; the rest keep their order',
    () {
      final recent = {packKey(c): 200, packKey(a): 100};
      final sorted = PackUsage.sortByRecent([a, b, c, d], (p) => p, recent);
      expect(sorted.map((p) => p.name), ['c', 'a', 'b', 'd']);
      expect(
        PackUsage.sortByRecent([a, b], (p) => p, const {}).map((p) => p.name),
        ['a', 'b'],
      );
    },
  );

  test('usage survives a restart', () async {
    final dir = await Directory.systemTemp.createTemp('tessera-usage');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/account/pack_usage.json');

    final first = PackUsage(file: file);
    first.used(b);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(await file.exists(), isTrue, reason: 'saved right away');

    final second = PackUsage(file: file);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(second.lastUsed(b), isNotNull);
    expect(second.lastUsed(a), isNull);
  });

  test('recent emoji: newest first, no duplicates, capped, saved', () async {
    final dir = await Directory.systemTemp.createTemp('tessera-usage');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/account/pack_usage.json');

    final first = PackUsage(file: file);
    first.used(b);
    for (var i = 0; i < PackUsage.maxRecentEmoji + 5; i++) {
      first.usedEmoji('e$i');
    }
    first.usedEmoji('e10');
    final cat = PackUsage.emojiKey(emoji: 'mxc://x/cat', shortcode: 'cat');
    first.usedEmoji(cat);
    final recent = first.recentEmoji();
    expect(recent.take(2), [cat, 'e10']);
    expect(recent.length, PackUsage.maxRecentEmoji);
    expect(recent.where((e) => e == 'e10').length, 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final second = PackUsage(file: file);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(second.recentEmoji(), recent);
    expect(second.lastUsed(b), isNotNull, reason: 'packs still load');
    expect(second.snapshot().keys, [packKey(b)]);
  });

  test('a snapshot does not change when packs are used later', () {
    final usage = PackUsage();
    usage.used(a);
    final snap = usage.snapshot();
    usage.used(b);
    expect(snap.containsKey(packKey(b)), isFalse);
  });

  test(
    'after sign-out nothing is written (the account folder is gone)',
    () async {
      final dir = await Directory.systemTemp.createTemp('tessera-usage');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/account/pack_usage.json');
      final usage = PackUsage(file: file)..close();
      usage.used(a);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await Directory('${dir.path}/account').exists(), isFalse);
    },
  );
}
