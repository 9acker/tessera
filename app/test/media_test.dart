import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/widgets/animated_frames.dart';
import 'package:tessera/widgets/mxc_image.dart';

import 'fake_rust.dart';

late FakeRust rust;

/// Image decoding runs outside the fake clock; give it real time.
Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> home(WidgetTester tester, List<dynamic> rooms) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add(rooms.cast());
  await settle(tester);
}

/// A loaded image (an `Image` inside the `MxcImage` labelled [label]).
Finder imageWithLabel(String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is MxcImage && w.semanticLabel == label),
  matching: find.byWidgetPredicate((w) => w is Image || w is AnimatedFrames),
);

void main() {
  setUp(() => rust = installFakeRust());

  testWidgets('chat list avatars load small thumbnails', (tester) async {
    await home(tester, [room('Family', avatar: 'mxc://example.org/fam')]);
    final req = rust.client.mediaRequests.lastWhere(
      (r) => r.handle == 'mxc://example.org/fam',
    );
    expect(req.maxSize, 44, reason: '44 px avatar at 1x');
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('broken avatars fall back to initials', (tester) async {
    rust.client.brokenMedia.add('mxc://example.org/gone');
    await home(tester, [room('Family', avatar: 'mxc://example.org/gone')]);
    expect(find.text('F'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('rooms without a picture never hit the network', (tester) async {
    await home(tester, [room('Family')]);
    expect(rust.client.mediaRequests, isEmpty);
  });

  group('in a chat', () {
    Future<FakeTimeline> open(
      WidgetTester tester,
      List<TimelineRow> rows,
    ) async {
      await home(tester, [room('Family', id: '!f:example.org')]);
      await tester.tap(find.text('Family'));
      await settle(tester);
      final t = rust.client.timelines['!f:example.org']!;
      t.reset(rows);
      await settle(tester);
      return t;
    }

    testWidgets(
      'photos prefer the attached thumbnail; tapping opens the original',
      (tester) async {
        await open(tester, [
          msg(
            r'$1',
            'beach.jpg',
            kind: MessageKind.image,
            media: 'mxc://x/full',
            thumbnail: 'mxc://x/thumb',
          ),
        ]);
        expect(
          rust.client.mediaRequests.map((r) => r.handle),
          contains('mxc://x/thumb'),
        );
        expect(
          rust.client.mediaRequests.map((r) => r.handle),
          isNot(contains('mxc://x/full')),
        );
        expect(imageWithLabel('beach.jpg'), findsOneWidget);

        await tester.tap(imageWithLabel('beach.jpg'));
        await settle(tester);
        await settle(tester); // a new route's first frame is offstage
        final full = rust.client.mediaRequests.lastWhere(
          (r) => r.handle == 'mxc://x/full',
        );
        expect(full.maxSize, isNull, reason: 'the viewer loads the original');
        expect(find.byType(InteractiveViewer), findsOneWidget);
      },
    );

    testWidgets('stickers load animated, without a bubble', (tester) async {
      await open(tester, [
        msg(
          r'$1',
          'party parrot',
          kind: MessageKind.sticker,
          media: 'mxc://x/parrot',
        ),
      ]);
      final req = rust.client.mediaRequests.lastWhere(
        (r) => r.handle == 'mxc://x/parrot',
      );
      expect(req.animated, isTrue);
      expect(imageWithLabel('party parrot'), findsOneWidget);
    });

    testWidgets('sender avatars show in group chats', (tester) async {
      await open(tester, [msg(r'$1', 'hi', avatar: 'mxc://x/bob')]);
      expect(
        rust.client.mediaRequests.map((r) => r.handle),
        contains('mxc://x/bob'),
      );
    });

    testWidgets('images that fail keep their caption visible', (tester) async {
      rust.client.brokenMedia.add('mxc://x/broken');
      await open(tester, [
        msg(
          r'$1',
          'lost.png',
          kind: MessageKind.image,
          media: 'mxc://x/broken',
        ),
      ]);
      expect(find.text('lost.png'), findsOneWidget);
      expect(imageWithLabel('lost.png'), findsNothing);
    });
  });
}
