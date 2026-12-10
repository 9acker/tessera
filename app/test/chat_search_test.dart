import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

const familyId = '!family:example.org';
final field = find.byKey(const ValueKey('chat-message-search'));
final composer = find.byKey(const ValueKey('composer'));

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Lets a jump scroll and load, frame by frame.
Future<void> frames(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  await settle(tester);
}

bool onScreen(WidgetTester tester, String text) {
  final found = find.text(text);
  if (found.evaluate().isEmpty) return false;
  final r = tester.getRect(found);
  return r.top >= 0 && r.bottom <= 800;
}

List<TimelineRow> filler(int n, {int from = 0}) => [
  for (var i = from; i < from + n; i++)
    msg('\$f$i', 'filler $i', ts: today(10, i % 60)),
];

SearchHit hit(String key, String snippet) => SearchHit(
  key: key,
  senderId: '@bob:example.org',
  senderName: 'Bob',
  timestamp: BigInt.from(today(8)),
  snippet: snippet,
);

/// Logged in with Family open, its timeline [t] showing [rows].
Future<void> openFamily(
  WidgetTester tester,
  FakeTimeline t,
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
  rust.client.rooms.add([room('Family', id: familyId)]);
  await settle(tester);
  rust.client.timelines[familyId] = t;
  await tester.tap(find.text('Family').first);
  await settle(tester);
  t.reset(rows);
  await settle(tester);
}

void main() {
  setUp(() => rust = installFakeRust());

  testWidgets('finds messages and jumps to one, loading older ones', (
    tester,
  ) async {
    final t = FakeTimeline()
      ..onSearch = (q) => [hit(r'$old', 'the PIN is 1234, keep it')];
    final newer = filler(30, from: 100);
    await openFamily(tester, t, newer);
    var pages = 0;
    t.onLoadOlder = () {
      pages++;
      // The hit comes with the third page.
      t.reset([
        for (var p = pages; p > 0; p--) ...[
          ...filler(30, from: p * 1000),
          if (p == 3) msg(r'$old', 'the PIN is 1234, keep it', ts: today(8)),
        ],
        ...newer,
      ]);
    };

    await tester.tap(find.byKey(const ValueKey('chat-search-open')));
    await settle(tester);
    expect(composer, findsNothing, reason: 'hidden while searching');
    await tester.enterText(field, '  pin ');
    await settle(tester);
    expect(t.searches, ['pin']);
    final tile = find.byKey(const ValueKey(r'search-hit-$old'));
    expect(tile, findsOneWidget);
    expect(find.textContaining('Only messages on this device'), findsOneWidget);

    await tester.tap(tile);
    await frames(tester);
    await frames(tester);
    expect(field, findsNothing, reason: 'search closed');
    expect(composer, findsOneWidget);
    expect(pages, greaterThanOrEqualTo(3));
    expect(onScreen(tester, 'the PIN is 1234, keep it'), isTrue);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('says when nothing is found; Escape ends the search', (
    tester,
  ) async {
    final t = FakeTimeline();
    await openFamily(tester, t, [msg(r'$1', 'hello')]);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(field, findsOneWidget, reason: 'Ctrl+F opens the search');

    await tester.enterText(field, 'nothing');
    await settle(tester);
    expect(find.text('No messages found'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(field, findsNothing);
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('No messages found'), findsNothing);
  });

  testWidgets('typing quickly searches once', (tester) async {
    final t = FakeTimeline();
    await openFamily(tester, t, [msg(r'$1', 'hello')]);
    await tester.tap(find.byKey(const ValueKey('chat-search-open')));
    await settle(tester);
    for (final q in ['h', 'he', 'hel']) {
      await tester.enterText(field, q);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await settle(tester);
    expect(t.searches, ['hel']);
    await tester.tap(find.byKey(const ValueKey('chat-search-close')));
    await settle(tester);
  });
}
