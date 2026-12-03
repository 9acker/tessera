import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// The chat list on a wide screen with Family open, showing [rows].
Future<FakeTimeline> openFamily(
  WidgetTester tester,
  List<TimelineRow> rows,
) async {
  tester.view.physicalSize = const Size(1200, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([
    room('Family', id: '!family:example.org'),
    room('Work', id: '!work:example.org'),
  ]);
  await settle(tester);
  await tester.tap(find.text('Family').first);
  await settle(tester);
  final t = rust.client.timelines['!family:example.org']!;
  t.reset(rows);
  await settle(tester);
  return t;
}

TimelineRow photo(
  String key,
  int minute, {
  String sender = '@bob:example.org',
  String? caption,
  ReplyQuote? reply,
  List<ReactionCount> reactions = const [],
  int second = 0,
}) => msg(
  key,
  '$key.jpg',
  kind: MessageKind.image,
  media: 'mxc://example.org/$key',
  sender: sender,
  caption: caption,
  reply: reply,
  reactions: reactions,
  ts: today(12, minute) + second * 1000,
  width: 800,
  height: 600,
);

Finder tile(String key) => find.byKey(ValueKey('tile-$key'));

void main() {
  setUp(() => rust = installFakeRust());

  testWidgets('photos sent together form a gallery', (tester) async {
    await openFamily(tester, [
      photo(r'$1', 0, caption: 'Holidays'),
      photo(r'$2', 0, second: 20),
      photo(r'$3', 1, second: 50),
      // More than two minutes after the first: on its own.
      photo(r'$4', 2, second: 30),
      // Someone else's.
      photo(r'$5', 2, second: 40, sender: '@carol:example.org'),
      msg(r'$6', 'nice', ts: today(12, 3)),
      // A caption starts a new one.
      photo(r'$7', 4),
      photo(r'$8', 4, caption: 'and this'),
    ]);
    expect(find.byKey(const ValueKey('gallery')), findsOneWidget);
    for (final k in [r'$1', r'$2', r'$3']) {
      expect(tile(k), findsOneWidget);
    }
    for (final k in [r'$4', r'$5', r'$7', r'$8']) {
      expect(tile(k), findsNothing);
    }
    expect(find.text('Holidays'), findsOneWidget);
    expect(find.text('and this'), findsOneWidget);
  });

  testWidgets('a tile\'s menu acts on that photo', (tester) async {
    final t = await openFamily(tester, [
      photo(r'$1', 0),
      photo(r'$2', 0, second: 5),
    ]);
    await tester.longPress(tile(r'$2'));
    await settle(tester);
    await tester.tap(find.text('Forward'));
    await settle(tester);
    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await settle(tester);
    expect(t.forwarded.single.keys, [r'$2']);
  });

  testWidgets('a gallery is selected as a whole', (tester) async {
    final t = await openFamily(tester, [
      photo(r'$1', 0),
      photo(r'$2', 0, second: 5),
      photo(r'$3', 0, second: 9),
    ]);
    await tester.longPress(tile(r'$3'));
    await settle(tester);
    await tester.tap(find.text('Select'));
    await settle(tester);
    expect(find.text('3 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Forward'));
    await settle(tester);
    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await settle(tester);
    expect(t.forwarded.single.keys, [r'$1', r'$2', r'$3']);
  });

  testWidgets('reactions add up; a tap takes back the own one', (tester) async {
    final t = await openFamily(tester, [
      photo(
        r'$1',
        0,
        reactions: [ReactionCount(key: '👍', count: 1, own: false)],
      ),
      photo(
        r'$2',
        0,
        second: 5,
        reactions: [ReactionCount(key: '👍', count: 2, own: true)],
      ),
    ]);
    expect(find.text('👍 3'), findsOneWidget);
    await tester.tap(find.text('👍 3'));
    await settle(tester);
    expect(t.reactions.single, (key: r'$2', reaction: '👍'));
  });

  testWidgets('a quote of a photo in a gallery jumps to it', (tester) async {
    await openFamily(tester, [
      photo(r'$1', 0),
      photo(r'$2', 0, second: 5),
      for (var i = 0; i < 59; i++) msg('\$f$i', 'filler $i', ts: today(13, i)),
      msg(
        r'$answer',
        'which one?',
        ts: today(14),
        reply: const ReplyQuote(key: r'$2', senderName: 'Bob', text: 'Photo'),
      ),
    ]);
    expect(tile(r'$2'), findsNothing);
    await tester.tap(find.byKey(const ValueKey(r'quote-$2')));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tile(r'$2'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });
}
