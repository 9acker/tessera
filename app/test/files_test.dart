import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/files.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/widgets/mxc_image.dart';

import 'fake_rust.dart';

late FakeRust rust;
late Directory downloads;
late List<String> picked;
late List<String> opened;

final composer = find.byKey(const ValueKey('composer'));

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
  await tester.pumpWidget(TesseraApp(session: session));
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
    downloads = Directory.systemTemp.createTempSync('tessera-dl');
    picked = [];
    opened = [];
    FilePlatform.pick = () async => picked;
    FilePlatform.downloadsDir = () async => downloads.path;
    FilePlatform.open = (path) async => opened.add(path);
  });
  tearDown(() => downloads.deleteSync(recursive: true));

  group('sending', () {
    testWidgets('videos are made smaller first, unless original quality', (
      tester,
    ) async {
      final t = await openChat(tester, [msg(r'$1', 'hello')]);
      final compressing = Completer<String>();
      void Function(double)? report;
      VideoCompression.compress = (path, onProgress) {
        report = onProgress;
        return compressing.future;
      };
      addTearDown(() => VideoCompression.compress = null);
      picked = ['/videos/trip.mp4'];
      await tester.tap(find.byTooltip('Attach photos or files'));
      await settle(tester);
      expect(find.text('Send video'), findsOneWidget);
      final toggle = find.byKey(const ValueKey('original-quality'));
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await settle(tester);

      expect(find.text('Making the video smaller…'), findsOneWidget);
      report!(0.4);
      await tester.pump();
      expect(find.text('Making the video smaller… 40%'), findsOneWidget);
      compressing.complete('/cache/trip.mp4');
      await settle(tester);
      expect(find.byKey(const ValueKey('video-progress')), findsNothing);
      expect(t.filesSent.single.path, '/cache/trip.mp4');
      expect(t.originals.single, isFalse);

      // Original quality: as it is.
      await tester.tap(find.byTooltip('Attach photos or files'));
      await settle(tester);
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('Sent as it is: larger'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await settle(tester);
      expect(t.filesSent.last.path, '/videos/trip.mp4');
      expect(t.originals.last, isTrue);
    });

    testWidgets('a video that cannot be compressed is sent as it is', (
      tester,
    ) async {
      final t = await openChat(tester, [msg(r'$1', 'hello')]);
      VideoCompression.compress = (path, _) async => throw 'no encoder';
      addTearDown(() => VideoCompression.compress = null);
      picked = ['/videos/odd.mkv'];
      await tester.tap(find.byTooltip('Attach photos or files'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await settle(tester);
      expect(t.filesSent.single.path, '/videos/odd.mkv');
    });

    testWidgets('plain files have no quality switch', (tester) async {
      await openChat(tester, [msg(r'$1', 'hello')]);
      picked = ['/docs/a.pdf', '/x/cat.gif'];
      await tester.tap(find.byTooltip('Attach photos or files'));
      await settle(tester);
      expect(find.byKey(const ValueKey('original-quality')), findsNothing);
    });

    testWidgets('chosen photos are confirmed with a caption, then sent', (
      tester,
    ) async {
      final t = await openChat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, 'From the trip');
      picked = ['/photos/beach.jpg', '/photos/sunset.png'];
      await tester.tap(find.byTooltip('Attach photos or files'));
      await settle(tester);

      expect(find.text('Send 2 photos'), findsOneWidget);
      final caption = find.byKey(const ValueKey('caption'));
      expect(
        tester.widget<TextField>(caption).controller!.text,
        'From the trip',
        reason: 'what was typed becomes the caption',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await settle(tester);

      expect(t.filesSent.map((f) => f.path), picked);
      expect(t.filesSent.map((f) => f.caption), ['From the trip', null]);
      expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
    });

    testWidgets('files sent while replying are a reply', (tester) async {
      final t = await openChat(tester, [msg(r'$1', 'Send me the slides')]);
      await tester.longPress(find.text('Send me the slides'));
      await settle(tester);
      await tester.tap(find.text('Reply'));
      await settle(tester);
      picked = ['/docs/slides.pdf'];
      await tester.tap(find.byTooltip('Attach photos or files'));
      await settle(tester);
      expect(find.text('Send file'), findsOneWidget);
      expect(find.text('slides.pdf'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await settle(tester);
      expect(t.filesSent.single.replyTo, r'$1');
      expect(t.filesSent.single.caption, isNull);
    });

    testWidgets('cancelling sends nothing and keeps the text', (tester) async {
      final t = await openChat(tester, []);
      await tester.enterText(composer, 'draft');
      picked = ['/docs/a.txt'];
      await tester.tap(find.byTooltip('Attach photos or files'));
      await settle(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(t.filesSent, isEmpty);
      expect(tester.widget<TextField>(composer).controller!.text, 'draft');

      picked = [];
      await tester.tap(find.byTooltip('Attach photos or files'));
      await settle(tester);
      expect(find.text('Send file'), findsNothing, reason: 'nothing chosen');
    });
  });

  group('receiving', () {
    testWidgets('files show name, size and type, and open on tap', (
      tester,
    ) async {
      await openChat(tester, [
        msg(
          r'$f',
          'notes.pdf',
          kind: MessageKind.file,
          media: 'mxc://example.org/notes',
          mimetype: 'application/pdf',
          size: 1240000,
          caption: 'For Tuesday',
        ),
      ]);
      expect(find.text('notes.pdf'), findsOneWidget);
      expect(find.text('1.2 MB · PDF'), findsOneWidget);
      expect(find.text('For Tuesday'), findsOneWidget);

      await tester.tap(find.text('notes.pdf'));
      await tester.pump(
        kDoubleTapTimeout,
      ); // the bubble also listens for double taps
      await settle(tester);
      final path = '${downloads.path}/notes.pdf';
      expect(opened, [path]);
      expect(rust.client.saved.single.$1, 'mxc://example.org/notes');

      await tester.tap(find.text('notes.pdf'));
      await tester.pump(
        kDoubleTapTimeout,
      ); // the bubble also listens for double taps
      expect(opened, [path, path]);
      expect(rust.client.saved, hasLength(1), reason: 'downloaded once');
    });

    testWidgets('photos show their caption; the viewer saves them', (
      tester,
    ) async {
      await openChat(tester, [
        msg(
          r'$p',
          'IMG_1.jpg',
          kind: MessageKind.image,
          media: 'mxc://example.org/photo',
          caption: 'Look at this',
        ),
      ]);
      expect(find.text('Look at this'), findsOneWidget);
      await tester.tap(find.byType(MxcImage));
      await tester.pump(kDoubleTapTimeout);
      await settle(tester);
      await tester.tap(find.byTooltip('Save'));
      await tester.pump(
        kDoubleTapTimeout,
      ); // the bubble also listens for double taps
      await settle(tester);
      expect(rust.client.saved.single.$3, 'IMG_1.jpg');
      expect(find.textContaining('Saved to'), findsOneWidget);
    });
  });

  test('sizes and type labels read naturally', () {
    expect(formatBytes(1), '1 byte');
    expect(formatBytes(999), '999 bytes');
    expect(formatBytes(1500), '1.5 KB');
    expect(formatBytes(820000), '820 KB');
    expect(formatBytes(3200000000), '3.2 GB');
    expect(fileTypeLabel('report.final.docx', null), 'DOCX');
    expect(fileTypeLabel('README', 'text/plain'), 'PLAIN');
    expect(fileTypeLabel('blob', 'application/octet-stream'), 'File');
  });
}
