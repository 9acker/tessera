import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/state/share.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

final rooms = [
  room('Family', id: '!family:example.org'),
  room('Work', id: '!work:example.org'),
];

/// The chat list on a phone, [rows] in Family, which is open.
Future<FakeTimeline> openFamily(
  WidgetTester tester,
  List<TimelineRow> rows,
) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add(rooms);
  await settle(tester);
  await tester.tap(find.text('Family').first);
  await settle(tester);
  final t = rust.client.timelines['!family:example.org']!;
  t.reset(rows);
  await settle(tester);
  return t;
}

Future<void> menu(WidgetTester tester, String message, String action) async {
  await tester.longPress(find.text(message));
  await settle(tester);
  await tester.tap(find.text(action));
  await settle(tester);
}

final rows = [
  msg(r'$1', 'hello', name: 'Bob'),
  msg(r'$2', 'how are you?', name: 'Bob'),
  msg(r'$3', 'fine', own: true),
];

void main() {
  setUp(() {
    rust = installFakeRust();
    ShareOut.available = false;
  });

  testWidgets('forward one message from its menu', (tester) async {
    final t = await openFamily(tester, rows);
    await menu(tester, 'hello', 'Forward');
    expect(find.text('Forward to…'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await settle(tester);

    expect(t.forwarded.single.keys, [r'$1']);
    expect(t.forwarded.single.roomId, '!work:example.org');
    expect(find.text('Forwarded to Work'), findsOneWidget);
    expect(find.text('hello'), findsOneWidget, reason: 'still in the chat');
  });

  testWidgets('select several, forward them in chat order', (tester) async {
    final t = await openFamily(tester, rows);
    await menu(tester, 'fine', 'Select');
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey(r'select-$1')));
    await settle(tester);
    expect(find.text('2 selected'), findsOneWidget);
    // Tapping again unselects.
    await tester.tap(find.byKey(const ValueKey(r'select-$2')));
    await tester.tap(find.byKey(const ValueKey(r'select-$2')));
    await settle(tester);
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byTooltip('Forward'));
    await settle(tester);
    expect(find.text('Forward 2 messages to…'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await settle(tester);
    expect(t.forwarded.single.keys, [r'$1', r'$3']);
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('copy several messages with their senders', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await openFamily(tester, rows);
    await menu(tester, 'hello', 'Select');
    await tester.tap(find.byKey(const ValueKey(r'select-$3')));
    await settle(tester);
    await tester.tap(find.byTooltip('Copy'));
    await settle(tester);
    expect(copied, 'Bob: hello\nAlice: fine');
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('back ends the selection, not the chat', (tester) async {
    await openFamily(tester, rows);
    await menu(tester, 'hello', 'Select');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.textContaining('selected'), findsNothing);
    expect(find.text('hello'), findsOneWidget);
  });

  testWidgets('share text with another app (Android)', (tester) async {
    ShareOut.available = true;
    final shared = <({String? text, List<OutgoingFile> files})>[];
    final original = ShareOut.send;
    ShareOut.send = ({
      String? text,
      List<OutgoingFile> files = const [],
    }) async => shared.add((text: text, files: files));
    addTearDown(() => ShareOut.send = original);

    await openFamily(tester, rows);
    await menu(tester, 'hello', 'Share');
    expect(shared.single.text, 'hello');

    await menu(tester, 'hello', 'Select');
    await tester.tap(find.byKey(const ValueKey(r'select-$2')));
    await settle(tester);
    await tester.tap(find.byTooltip('Share'));
    await settle(tester);
    expect(shared.last.text, 'hello\n\nhow are you?');
  });
}
