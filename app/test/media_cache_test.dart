import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tessera/widgets/mxc_image.dart';

void main() {
  test('animated loads run a few at a time, in request order', () async {
    final pending = <String, Completer<Uint8List>>{};
    final started = <String>[];
    final cache = MediaCache((handle, size, animated) {
      started.add(handle);
      return (pending[handle] = Completer<Uint8List>()).future;
    }, maxAnimatedLoads: 2);

    final results = [
      for (final h in ['a', 'b', 'c', 'd'])
        cache.get(h, maxSize: 128, animated: true),
    ];
    await Future<void>.delayed(Duration.zero);
    expect(started, ['a', 'b'], reason: 'only two at once');

    pending['a']!.complete(Uint8List(1));
    await results[0];
    await Future<void>.delayed(Duration.zero);
    expect(started, [
      'a',
      'b',
      'c',
    ], reason: 'the next one starts when one finishes');

    pending['b']!.completeError('offline');
    await expectLater(results[1], throwsA('offline'));
    await Future<void>.delayed(Duration.zero);
    expect(started, ['a', 'b', 'c', 'd'], reason: 'failures free a slot too');
  });

  test('still images are not queued behind animations', () async {
    final started = <String>[];
    final cache = MediaCache((handle, size, animated) {
      started.add('$handle${animated ? '*' : ''}');
      return Completer<Uint8List>().future;
    }, maxAnimatedLoads: 1);
    cache.get('a', animated: true);
    cache.get('b', animated: true);
    cache.get('avatar');
    await Future<void>.delayed(Duration.zero);
    expect(started, ['a*', 'avatar']);
  });

  test('repeated requests share one load', () async {
    var loads = 0;
    final cache = MediaCache((handle, size, animated) async {
      loads++;
      return Uint8List(1);
    });
    await Future.wait([
      cache.get('x'),
      cache.get('x'),
      cache.get('x', maxSize: 64),
    ]);
    expect(loads, 2, reason: 'different sizes are different loads');
    expect(cache.has('x'), isTrue);
  });
}
