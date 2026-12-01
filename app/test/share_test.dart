import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/state/share.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> home(
  WidgetTester tester,
  List<ChatListEntry> rooms, {
  Size size = const Size(400, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(session: session));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add(rooms);
  await settle(tester);
}

final rooms = [
  room('Family', id: '!family:example.org'),
  room('Work', id: '!work:example.org'),
];

void main() {
  setUp(() {
    rust = installFakeRust();
    SharedFiles.pending.value = null;
  });

  for (final (layout, size) in [
    ('phone', const Size(400, 800)),
    ('desktop', const Size(1200, 800)),
  ]) {
    testWidgets('shared photos go to the chosen chat ($layout)', (
      tester,
    ) async {
      await home(tester, rooms, size: size);
      SharedFiles.pending.value = ['/shared/a.jpg', '/shared/b.png'];
      await settle(tester);

      await settle(tester);
      expect(find.text('Send 2 photos to…'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('share-search')), 'wor');
      await settle(tester);
      expect(find.widgetWithText(ListTile, 'Family'), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, 'Work'));
      await settle(tester);
      await settle(tester);

      expect(find.text('Send 2 photos'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('caption')), 'Look');
      // Phones: a full-screen page with a send button; desktops: a dialog.
      await tester.tap(
        layout == 'phone'
            ? find.byKey(const ValueKey('send-attachments'))
            : find.widgetWithText(FilledButton, 'Send'),
      );
      await settle(tester);

      final t = rust.client.timelines['!work:example.org']!;
      expect(t.filesSent.map((f) => f.path), [
        '/shared/a.jpg',
        '/shared/b.png',
      ]);
      expect(t.filesSent.first.caption, 'Look');
      expect(SharedFiles.pending.value, isNull);
    });
  }

  testWidgets('closing the chat picker sends nothing', (tester) async {
    await home(tester, rooms);
    SharedFiles.pending.value = ['/shared/a.jpg'];
    await settle(tester);
    await settle(tester);
    expect(find.text('Send photo to…'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await settle(tester);
    expect(find.text('Send photo to…'), findsNothing);
    expect(rust.client.timelines, isEmpty);
  });

  testWidgets('a share waits for the chat list', (tester) async {
    SharedFiles.pending.value = ['/shared/a.jpg'];
    await home(tester, rooms);
    await settle(tester);
    expect(find.text('Send photo to…'), findsOneWidget);
  });
}
