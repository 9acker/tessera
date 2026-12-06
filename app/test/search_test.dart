import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/screens/chat_list_screen.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

final search = find.byKey(const ValueKey('chat-search'));

Future<void> home(
  WidgetTester tester, {
  Size size = const Size(1200, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([
    room('Family', id: '!family:x'),
    room('José', id: '!jose:x', direct: true),
    room('Board games night', id: '!games:x'),
    room('Gaming', id: '!gaming:x'),
  ]);
  await settle(tester);
}

void main() {
  setUp(() => rust = installFakeRust());

  test('matching ignores case and accents and ranks word starts first', () {
    final rooms = [
      room('Board games night'),
      room('Gaming'),
      room('José'),
      room('Family'),
    ];
    List<String> names(String q) =>
        filterChats(rooms, q).map((r) => r.name).toList();
    expect(names('GAM'), ['Board games night', 'Gaming']);
    expect(names('jose'), ['José']);
    expect(names('night'), ['Board games night']);
    expect(names('ami'), [
      'Gaming',
      'Family',
    ], reason: 'inside a word matches too, in list order');
    expect(names('games'), [
      'Board games night',
    ], reason: 'word starts rank first');
    expect(names('  '), hasLength(4));
    expect(names('zzz'), isEmpty);
  });

  testWidgets('typing filters the list; clearing brings everything back', (
    tester,
  ) async {
    await home(tester);
    await tester.enterText(search, 'gam');
    await settle(tester);
    expect(find.text('Board games night'), findsOneWidget);
    expect(find.text('Gaming'), findsOneWidget);
    expect(find.text('Family'), findsNothing);

    await tester.enterText(search, 'xyz');
    await settle(tester);
    expect(find.text('No chats match “xyz”.'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear search'));
    await settle(tester);
    expect(find.text('Family'), findsOneWidget);
    expect(find.text('Gaming'), findsOneWidget);
  });

  testWidgets('Enter opens the first match', (tester) async {
    await home(tester);
    await tester.enterText(search, 'jose');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
    expect(rust.client.timelines.keys, ['!jose:x']);
  });

  testWidgets('Ctrl+K focuses search, Escape clears it', (tester) async {
    await home(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);

    await tester.enterText(search, 'fam');
    await settle(tester);
    expect(find.text('Gaming'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.text('Gaming'), findsOneWidget);
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
  });

  testWidgets('Back clears the search before leaving the app', (tester) async {
    await home(tester, size: const Size(400, 800));
    await tester.enterText(search, 'fam');
    await settle(tester);
    expect(find.text('Gaming'), findsNothing);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await settle(tester);
    expect(find.text('Gaming'), findsOneWidget);
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
  });

  testWidgets('works the same on phones', (tester) async {
    await home(tester, size: const Size(400, 800));
    await tester.enterText(search, 'fam');
    await settle(tester);
    await tester.tap(find.text('Family'));
    await settle(tester);
    expect(find.byType(BackButton), findsOneWidget);
  });
}
