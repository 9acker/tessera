import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/calls.dart';
import 'package:tessera/state/call.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Media that "connects" at once; tests change it like the SFU would.
class FakeMedia extends CallMedia {
  FakeMedia(this.video, [this.keys]) : cameraOn = video;
  final bool video;
  final Stream<CallMediaKey>? keys;
  final lostCompleter = Completer<void>();
  int disconnects = 0;
  final others = <CallTile>[];

  @override
  bool micOn = true;
  @override
  bool cameraOn;

  @override
  List<CallTile> get tiles => [
    CallTile(id: 'me', userId: '@me:example.org', local: true, muted: !micOn),
    ...others,
  ];

  @override
  Future<void> get lost => lostCompleter.future;

  @override
  Future<void> setMic(bool on) async {
    micOn = on;
    notifyListeners();
  }

  @override
  Future<void> setCamera(bool on) async {
    cameraOn = on;
    notifyListeners();
  }

  @override
  Future<void> disconnect() async => disconnects++;
}

Future<void> home(WidgetTester tester, {int inCall = 0}) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(session: session));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([
    room('Family', id: '!family:example.org', inCall: inCall),
  ]);
  await settle(tester);
}

void main() {
  late List<FakeMedia> media;

  setUp(() {
    rust = installFakeRust();
    media = [];
    CallPlatform.connect =
        ({required url, required token, required video, keys}) async {
          final m = FakeMedia(video, keys);
          media.add(m);
          return m;
        };
  });

  tearDown(() async {
    await CallController.current.value?.hangUp();
  });

  testWidgets('a video call starts from the chat header and hangs up', (
    tester,
  ) async {
    await home(tester);
    await tester.tap(find.text('Family').first);
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('video-call')));
    await settle(tester);
    expect(rust.client.calls.single.room, '!family:example.org');
    expect(rust.client.calls.single.video, isTrue);
    expect(media.single.cameraOn, isTrue);
    expect(find.text('You'), findsOneWidget);

    media.single.others.add(
      const CallTile(id: 'b', userId: '@bob:example.org', muted: true),
    );
    media.single.notifyListeners();
    await settle(tester);
    expect(find.text('bob'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('call-mic')));
    await settle(tester);
    expect(media.single.micOn, isFalse);

    await tester.tap(find.byKey(const ValueKey('call-hang-up')));
    await settle(tester);
    expect(media.single.disconnects, 1);
    expect(rust.client.calls.single.leaves, 1);
    expect(CallController.current.value, isNull);
    expect(find.text('You'), findsNothing, reason: 'the call screen closed');
  });

  testWidgets('a running call shows in the list and can be joined', (
    tester,
  ) async {
    await home(tester, inCall: 2);
    expect(find.byKey(const ValueKey('in-call')), findsOneWidget);
    await tester.tap(find.text('Family').first);
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('join-call')));
    await settle(tester);
    expect(rust.client.calls, hasLength(1));

    // Closing the call screen keeps the call; the bar brings it back.
    await tester.pageBack();
    await settle(tester);
    await tester.pump(); // the bar learns the screen closed
    expect(find.byKey(const ValueKey('ongoing-call')), findsOneWidget);
    expect(rust.client.calls.single.leaves, 0);
    await tester.tap(find.byKey(const ValueKey('ongoing-call')));
    await settle(tester);
    expect(find.text('You'), findsOneWidget);
  });

  testWidgets('the server ending the call closes it', (tester) async {
    await home(tester);
    await tester.tap(find.text('Family').first);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('voice-call')));
    await settle(tester);
    expect(media.single.cameraOn, isFalse);

    media.single.lostCompleter.complete();
    await settle(tester);
    await settle(tester);
    expect(CallController.current.value, isNull);
    expect(rust.client.calls.single.leaves, 1);
    expect(find.text('You'), findsNothing);
  });

  testWidgets('a failed join says why', (tester) async {
    rust.client.callError = Exception('no LiveKit service');
    await home(tester);
    await tester.tap(find.text('Family').first);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('voice-call')));
    await settle(tester);
    await settle(tester);
    expect(find.textContaining('no LiveKit service'), findsOneWidget);
    expect(CallController.current.value, isNull);
  });

  testWidgets('encrypted chats get encrypted media with the keys', (
    tester,
  ) async {
    rust.client.encryptedCalls = true;
    await home(tester);
    await tester.tap(find.text('Family').first);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('voice-call')));
    await settle(tester);
    final keys = media.single.keys;
    expect(
      keys,
      rust.client.calls.single.keys!.stream,
      reason: 'the media gets the call keys',
    );
  });

  test('LiveKit identities map to Matrix users', () {
    expect(userIdOf('@bob:example.org:DEVICE'), '@bob:example.org');
    expect(userIdOf('@bob:example.org'), '@bob:example.org');
  });
}
