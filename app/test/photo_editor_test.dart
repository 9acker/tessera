import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/state/files.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/widgets/photo_editor.dart';

import 'fake_rust.dart';

/// A 40×20 red PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAACgAAAAUCAIAAABwJOjsAAAAJElEQVR4nGM4ISc3IIhh1OJRi0ctHrV41OJRi0ctHrV45FgMAFLhLK5mrmiuAAAAAElFTkSuQmCC',
);

late FakeRust rust;
late Directory dir;
late List<(String, PhotoEdit)> edits;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// The editor reads the photo for real: put it in the image cache first (real
/// I/O only works in `runAsync`), then let the editor find it there.
Future<void> loadPhoto(WidgetTester tester, String path) async {
  final context = tester.element(find.byType(Scaffold).first);
  await tester.runAsync(() => precacheImage(FileImage(File(path)), context));
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  await settle(tester);
}

Future<String> photo(String name) async {
  final f = File('${dir.path}/$name');
  await f.writeAsBytes(_png);
  return f.path;
}

Future<void> openChat(WidgetTester tester) async {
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
  rust.client.timelines['!family:example.org']!.reset([]);
  await settle(tester);
}

void main() {
  setUp(() {
    rust = installFakeRust();
    dir = Directory.systemTemp.createTempSync('tessera-edit');
    edits = [];
    FilePlatform.editImage = (path, edit) async {
      edits.add((path, edit));
      return '${dir.path}/edited-${edits.length}.png';
    };
  });
  tearDown(() => dir.deleteSync(recursive: true));

  testWidgets('a photo is turned and cropped square before sending', (
    tester,
  ) async {
    await openChat(tester);
    final path = await tester.runAsync(() => photo('beach.png'));
    FilePlatform.pick = () async => [path!];
    await tester.tap(find.byTooltip('Attach photos or files'));
    await settle(tester);

    await loadPhoto(tester, path!);
    await tester.tap(find.byKey(const ValueKey('edit-photo-0')));
    await settle(tester);
    expect(find.text('Edit photo'), findsOneWidget);
    await tester.tap(find.byTooltip('Rotate'));
    await tester.pump();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Square'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('edit-done')));
    await settle(tester);

    // Turned: 20×40; the square is its full width, centred.
    final (from, edit) = edits.single;
    expect(from, path);
    expect(edit.quarterTurns, 1);
    expect(edit.crop.left, closeTo(0, 1e-6));
    expect(edit.crop.width, closeTo(1, 1e-6));
    expect(edit.crop.top, closeTo(0.25, 1e-6));
    expect(edit.crop.height, closeTo(0.5, 1e-6));

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    final t = rust.client.timelines['!family:example.org']!;
    expect(t.filesSent.single.path, '${dir.path}/edited-1.png');
  });

  testWidgets('dragging a corner crops; editing again starts from it', (
    tester,
  ) async {
    await openChat(tester);
    final path = await tester.runAsync(() => photo('a.png'));
    FilePlatform.pick = () async => [path!];
    await tester.tap(find.byTooltip('Attach photos or files'));
    await settle(tester);
    await loadPhoto(tester, path!);
    await tester.tap(find.byKey(const ValueKey('edit-photo-0')));
    await settle(tester);

    final stage = tester.getRect(find.byKey(const ValueKey('crop-stage')));
    // The 2:1 photo fills the stage's width (24 px margin), centred.
    final shownWidth = stage.width - 48;
    final topLeft = Offset(stage.left + 24, stage.center.dy - shownWidth / 4);
    await tester.dragFrom(
      topLeft + const Offset(2, 2),
      Offset(shownWidth / 4, 0),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('edit-done')));
    await settle(tester);
    final first = edits.single.$2;
    expect(first.quarterTurns, 0);
    expect(first.crop.left, closeTo(0.25, 0.02));
    expect(first.crop.right, closeTo(1, 1e-6));

    // Again: the editor shows the last crop; cancelling keeps it.
    await loadPhoto(tester, path);
    await tester.tap(find.byKey(const ValueKey('edit-photo-0')));
    await settle(tester);
    expect(find.text('Reset'), findsOneWidget);
    await tester.tap(find.byType(CloseButton).last);
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await settle(tester);
    expect(
      rust.client.timelines['!family:example.org']!.filesSent.single.path,
      '${dir.path}/edited-1.png',
    );
  });

  testWidgets('GIFs and files have no crop button', (tester) async {
    await openChat(tester);
    FilePlatform.pick = () async => ['/x/cat.gif', '/x/dog.jpg'];
    await tester.tap(find.byTooltip('Attach photos or files'));
    await settle(tester);
    expect(find.byKey(const ValueKey('edit-photo-0')), findsNothing);
    expect(find.byKey(const ValueKey('edit-photo-1')), findsOneWidget);
  });
}
