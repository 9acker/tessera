import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/files.dart';
import 'package:tessera/state/media_player.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/widgets/media_players.dart';

import 'fake_rust.dart';

late FakeRust rust;
late List<FakePlayer> players;
late List<String> picked;

/// Plays nothing; records what the UI asks.
class FakePlayer extends MediaPlayer {
  FakePlayer(this.path);
  final String path;
  final calls = <String>[];
  bool disposed = false;
  var _state = const PlayerState(duration: Duration(seconds: 65));

  @override
  PlayerState get state => _state;

  void _set({bool? playing, Duration? position}) {
    _state = PlayerState(
      duration: _state.duration,
      playing: playing ?? _state.playing,
      position: position ?? _state.position,
    );
    notifyListeners();
  }

  @override
  Future<void> play() async {
    calls.add('play');
    _set(playing: true);
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    _set(playing: false);
  }

  @override
  Future<void> seek(Duration to) async {
    calls.add('seek ${to.inSeconds}');
    _set(position: to);
  }

  @override
  Widget view() => const ColoredBox(color: Colors.black);

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<FakeTimeline> openChat(
  WidgetTester tester,
  List<TimelineRow> rows,
) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([room('Family', id: '!family:example.org')]);
  await settle(tester);
  await tester.tap(find.text('Family').first);
  await settle(tester);
  final t = rust.client.timelines['!family:example.org']!;
  t.reset(rows);
  await settle(tester);
  return t;
}

void main() {
  setUp(() {
    rust = installFakeRust();
    players = [];
    picked = [];
    PlayerPlatform.open = (path) async => FakePlayer(path)..let(players.add);
    PlayerPlatform.probe = (path, {required video}) async => MediaPreview(
      thumbnail: video ? fakeJpeg : null,
      width: video ? 1280 : null,
      height: video ? 720 : null,
      durationMs: 4000,
    );
    FilePlatform.pick = () async => picked;
    NetworkPlatform.autoDownloadAllowed = () async => true;
  });
  tearDown(() {
    NowPlaying.stop();
    LocalPreviews.reset();
    final cache = Directory('${Directory.systemTemp.path}/tessera-media');
    if (cache.existsSync()) cache.deleteSync(recursive: true);
  });

  testWidgets('videos show their frame and length, and play full screen', (
    tester,
  ) async {
    await openChat(tester, [
      msg(
        r'$v',
        'clip.mp4',
        kind: MessageKind.video,
        media: 'mxc://example.org/clip',
        thumbnail: 'mxc://example.org/frame',
        width: 1280,
        height: 720,
        duration: 12500,
      ),
    ]);
    expect(find.text('0:12'), findsOneWidget);
    expect(
      rust.client.mediaRequests.map((r) => r.handle),
      contains('mxc://example.org/frame'),
      reason: 'the preview, not the video, is loaded',
    );

    await tester.tap(find.byType(VideoTile));
    // The bubble also takes double taps (❤️): a single tap waits that out.
    await settle(tester);
    await settle(tester);
    expect(rust.client.saved.single.$1, 'mxc://example.org/clip');
    final p = players.single;
    expect(p.calls, ['play']);
    expect(find.text('0:00 / 1:05'), findsOneWidget);

    await tester.tap(find.byTooltip('Pause'));
    await settle(tester);
    expect(p.calls, ['play', 'pause']);

    await tester.tap(find.byType(BackButton));
    await settle(tester);
    expect(p.disposed, isTrue, reason: 'closing the player releases it');

    // Downloaded once: playing again uses the copy.
    await tester.tap(find.byType(VideoTile));
    // The bubble also takes double taps (❤️): a single tap waits that out.
    await settle(tester);
    await settle(tester);
    expect(rust.client.saved, hasLength(1));
    expect(players, hasLength(2));
  });

  testWidgets('videos without a preview get one made here, if small', (
    tester,
  ) async {
    final probed = <String>[];
    PlayerPlatform.probe = (path, {required video}) async {
      probed.add(path);
      return MediaPreview(
        thumbnail: fakeJpeg,
        width: 720,
        height: 1280,
        durationMs: 9000,
      );
    };
    await openChat(tester, [
      // Like from some bridges: no thumbnail, size or length.
      msg(
        r'$small',
        'bridged.mp4',
        kind: MessageKind.video,
        media: 'mxc://example.org/small',
        size: 3000000,
      ),
      msg(
        r'$big',
        'long.mp4',
        kind: MessageKind.video,
        media: 'mxc://example.org/big',
        size: 90000000,
        // Not right after the first: no gallery.
        ts: today(13),
      ),
    ]);
    await settle(tester);
    expect(rust.client.saved.map((s) => s.$1), ['mxc://example.org/small']);
    expect(probed.single, endsWith('/bridged.mp4'));
    expect(find.byKey(const ValueKey('local-preview')), findsOneWidget);
    expect(find.text('0:09'), findsOneWidget, reason: 'length from the probe');
    final tile = tester.getSize(
      find.ancestor(
        of: find.byKey(const ValueKey('local-preview')),
        matching: find.byType(VideoTile),
      ),
    );
    expect(tile.height, greaterThan(tile.width), reason: 'portrait, as probed');
  });

  testWidgets('on mobile data, previews wait until the video is played', (
    tester,
  ) async {
    NetworkPlatform.autoDownloadAllowed = () async => false;
    await openChat(tester, [
      msg(
        r'$small',
        'bridged.mp4',
        kind: MessageKind.video,
        media: 'mxc://example.org/small',
        size: 3000000,
      ),
    ]);
    await settle(tester);
    expect(rust.client.saved, isEmpty, reason: 'nothing downloaded unasked');

    await tester.tap(find.byType(VideoTile));
    await settle(tester);
    await settle(tester);
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    expect(rust.client.saved, hasLength(1), reason: 'once, for playing');
    expect(find.byKey(const ValueKey('local-preview')), findsOneWidget);
  });

  testWidgets('audio plays in the chat, one at a time', (tester) async {
    await openChat(tester, [
      msg(
        r'$a1',
        'note.ogg',
        kind: MessageKind.audio,
        media: 'mxc://example.org/a1',
        duration: 4000,
      ),
      msg(
        r'$a2',
        'song.mp3',
        kind: MessageKind.audio,
        media: 'mxc://example.org/a2',
      ),
    ]);
    expect(find.text('0:04'), findsOneWidget);
    await tester.tap(find.byTooltip('Play').first);
    await settle(tester);
    final first = players.single;
    expect(first.calls, ['play']);
    expect(find.byTooltip('Pause'), findsOneWidget);

    await tester.tap(find.byTooltip('Play').last);
    await settle(tester);
    expect(first.disposed, isTrue, reason: 'the second one stops the first');
    expect(players.last.calls, ['play']);
    expect(find.byTooltip('Pause'), findsOneWidget);
  });

  testWidgets('sent videos carry size, length and a frame', (tester) async {
    final t = await openChat(tester, []);
    picked = ['/videos/trip.mp4', '/docs/a.pdf'];
    await tester.tap(find.byTooltip('Attach photos or files'));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    final video = t.previews.first!;
    expect((video.width, video.height, video.durationMs), (1280, 720, 4000));
    expect(video.thumbnail, isNotNull);
    expect(t.previews.last, isNull, reason: 'other files need none');
  });
}

extension<T> on T {
  void let(void Function(T) f) => f(this);
}
