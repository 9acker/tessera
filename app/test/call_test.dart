import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/calls.dart';
import 'package:tessera/src/rust/api/members.dart';
import 'package:tessera/state/call.dart';
import 'package:tessera/state/notifications.dart';
import 'package:tessera/state/ringtone.dart';
import 'package:tessera/state/accounts.dart';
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
  bool screenShareOn = false;

  /// Sources shared so far (null: Android's own choice).
  final shared = <String?>[];

  @override
  Future<void> setScreenShare(bool on, {String? sourceId}) async {
    screenShareOn = on;
    if (on) shared.add(sourceId);
    notifyListeners();
  }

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
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([
    room('Family', id: '!family:example.org', inCall: inCall),
  ]);
  await settle(tester);
}

/// Ends a call a test leaves running (its timers must stop before the test ends).
Future<void> hangUp(WidgetTester tester) async {
  await CallController.current.value?.hangUp();
  await settle(tester);
}

void main() {
  late List<FakeMedia> media;

  late List<bool> keptAlive;
  late List<bool> sharingService;
  ScreenChoice? choice;
  late int ringing;
  late bool locked;
  late bool unlocks;
  late List<bool> overLock;
  late int toBackground;

  setUp(() {
    rust = installFakeRust();
    media = [];
    keptAlive = [];
    sharingService = [];
    choice = const ScreenChoice('screen-1');
    CallPlatform.keepAlive = (on, title, {screen = false}) async {
      keptAlive.add(on);
      if (on) sharingService.add(screen);
    };
    CallPlatform.canShareScreen = () => true;
    CallPlatform.chooseScreen = (_) async => choice;
    CallPlatform.watchScreenCapture = () async {};
    ringing = 0;
    locked = false;
    unlocks = true;
    overLock = [];
    toBackground = 0;
    CallPlatform.isLocked = () async => locked;
    CallPlatform.unlock = () async => unlocks;
    CallPlatform.showOverLockScreen = (on) async => overLock.add(on);
    CallPlatform.toBackground = () async => toBackground++;
    Ringtone.start = () async => ringing++;
    Ringtone.stop = () async => ringing--;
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
    expect(keptAlive, [true, false], reason: 'background service on, off');
    expect(CallController.current.value, isNull);
    expect(find.text('You'), findsNothing, reason: 'the call screen closed');
  });

  testWidgets('tiles show display names, with the account in small', (
    tester,
  ) async {
    await home(tester);
    await tester.tap(find.text('Family').first);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('video-call')));
    await settle(tester);
    media.single.others.add(
      const CallTile(id: 'b', userId: '@bob:example.org'),
    );
    media.single.notifyListeners();
    await settle(tester);
    expect(find.text('bob'), findsOneWidget, reason: 'unknown yet: the ID');

    // Bob joined the chat after the call loaded it: asked again.
    rust.client.members = const [
      Member(
        userId: '@bob:example.org',
        displayName: 'Bob Builder',
        role: Role.member,
        invited: false,
      ),
    ];
    media.single.others.add(
      const CallTile(id: 'c', userId: '@carol:example.org'),
    );
    media.single.notifyListeners();
    await settle(tester);
    expect(find.text('Bob Builder'), findsOneWidget);
    expect(find.text('@bob:example.org'), findsOneWidget);
    expect(find.text('@me:example.org'), findsNothing, reason: 'not on "You"');
    await hangUp(tester);
  });

  testWidgets('without a call service of our own, starting asks the other '
      'one to call instead', (tester) async {
    await home(tester);
    rust.client.callService = false;
    rust.client.rooms.add([
      room('Florian', id: '!florian:example.org', direct: true),
    ]);
    await settle(tester);
    await tester.tap(find.text('Florian').first);
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('voice-call')));
    await settle(tester);
    expect(rust.client.calls, isEmpty, reason: 'nothing to call through');
    expect(find.text('Your server can’t start calls'), findsOneWidget);
    expect(
      find.textContaining('example.org has no call service'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('ask-to-call')));
    await settle(tester);
    final sent = rust.client.timelines['!florian:example.org']!.sent;
    expect(sent.single.body, contains('Could you call me?'));
  });

  testWidgets(
    'a running call can be joined without a call service of our own',
    (tester) async {
      await home(tester, inCall: 1);
      rust.client.callService = false;
      await tester.tap(find.text('Family').first);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('join-call')));
      await settle(tester);
      expect(rust.client.calls, hasLength(1));
      await hangUp(tester);
    },
  );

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
    await hangUp(tester);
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
    await hangUp(tester);
  });

  group('screen sharing', () {
    Future<void> call(WidgetTester tester) async {
      await home(tester);
      await tester.tap(find.text('Family').first);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-call')));
      await settle(tester);
    }

    final share = find.byKey(const ValueKey('call-screen-share'));

    testWidgets('shares the chosen screen and stops again', (tester) async {
      await call(tester);
      await tester.tap(share);
      await settle(tester);
      expect(media.single.shared, ['screen-1']);
      expect(media.single.screenShareOn, isTrue);
      expect(sharingService.last, isTrue, reason: 'the service says so first');

      await tester.tap(share);
      await settle(tester);
      expect(media.single.screenShareOn, isFalse);
      expect(sharingService.last, isFalse);
      await hangUp(tester);
    });

    testWidgets('the system stopping the capture stops sharing', (
      tester,
    ) async {
      await call(tester);
      await tester.tap(share);
      await settle(tester);
      expect(media.single.screenShareOn, isTrue);
      CallPlatform.screenCaptureStopped.add(null);
      await settle(tester);
      expect(media.single.screenShareOn, isFalse, reason: 'no black screen');
      expect(sharingService.last, isFalse);
      await hangUp(tester);
    });

    testWidgets('cancelling the choice shares nothing', (tester) async {
      choice = null;
      await call(tester);
      await tester.tap(share);
      await settle(tester);
      expect(media.single.shared, isEmpty);
      expect(sharingService.where((s) => s), isEmpty);
      await hangUp(tester);
    });

    testWidgets('a shared screen fills the call, people below', (tester) async {
      await call(tester);
      media.single.others.addAll(const [
        CallTile(id: 'b', userId: '@bob:example.org'),
        CallTile(id: 'b:screen', userId: '@bob:example.org', screen: true),
      ]);
      media.single.notifyListeners();
      await settle(tester);
      final screen = tester.getSize(
        find.byKey(const ValueKey('call-tile-b:screen')),
      );
      final bob = tester.getSize(find.byKey(const ValueKey('call-tile-b')));
      expect(screen.height, greaterThan(bob.height * 2));
      expect(find.text('bob · screen'), findsOneWidget);
      await hangUp(tester);
    });
  });

  group('direct chats', () {
    const bob = CallTile(id: 'b', userId: '@bob:example.org');

    Future<void> call(WidgetTester tester) async {
      await home(tester);
      await tester.tap(find.text('Family').first);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-call')));
      await settle(tester);
    }

    testWidgets('the call ends when the other one hangs up', (tester) async {
      rust.client.directRing = r'$ours';
      await call(tester);
      media.single.others.add(bob);
      media.single.notifyListeners();
      await settle(tester);

      media.single.others.clear();
      media.single.notifyListeners();
      await settle(tester);
      expect(CallController.current.value, isNotNull, reason: 'a grace period');
      await tester.pump(CallController.aloneGrace);
      await settle(tester);
      expect(CallController.current.value, isNull);
      expect(rust.client.calls.single.leaves, 1);
      expect(find.text('Family left the call'), findsOneWidget);
    });

    testWidgets('the call ends when the other one\'s membership goes', (
      tester,
    ) async {
      // Their app died: the LiveKit connection lingers, the membership ends.
      rust.client.directRing = r'$ours';
      await call(tester);
      rust.client.callMembers.add([rust.client.userId(), '@bob:example.org']);
      media.single.others.add(bob);
      media.single.notifyListeners();
      await settle(tester);
      expect(CallController.current.value, isNotNull);

      rust.client.callMembers.add([rust.client.userId()]);
      await settle(tester);
      await tester.pump(CallController.aloneGrace);
      await settle(tester);
      expect(CallController.current.value, isNull);
      expect(find.text('Family left the call'), findsOneWidget);
    });

    testWidgets('a quick reconnect keeps the call', (tester) async {
      rust.client.directRing = r'$ours';
      await call(tester);
      media.single.others.add(bob);
      media.single.notifyListeners();
      await settle(tester);
      media.single.others.clear();
      media.single.notifyListeners();
      await settle(tester);
      media.single.others.add(bob);
      media.single.notifyListeners();
      await tester.pump(CallController.aloneGrace * 2);
      expect(CallController.current.value, isNotNull);
      await CallController.current.value!.hangUp();
      await settle(tester);
    });

    testWidgets('declining our ring ends the call', (tester) async {
      rust.client.directRing = r'$ours';
      await call(tester);
      CallRing declined(String id) => CallRing(
        declined: false,
        rejected: true,
        eventId: id,
        roomId: '!family:example.org',
        roomName: '',
        senderId: '@bob:example.org',
        senderName: '',
        video: false,
        expiresAt: BigInt.zero,
      );
      rust.client.rings.add(declined(r'$other'));
      await settle(tester);
      expect(CallController.current.value, isNotNull, reason: 'not our ring');
      expect(
        find.byKey(const ValueKey('incoming-call')),
        findsNothing,
        reason: 'a decline never rings',
      );

      rust.client.rings.add(declined(r'$ours'));
      await settle(tester);
      await settle(tester);
      expect(CallController.current.value, isNull);
      expect(rust.client.calls.single.leaves, 1);
      expect(find.text('Family declined the call'), findsOneWidget);
    });

    testWidgets('nobody answering ends the call', (tester) async {
      rust.client.directRing = r'$ours';
      await call(tester);
      await tester.pump(CallController.ringFor);
      await settle(tester);
      expect(CallController.current.value, isNull);
      expect(rust.client.calls.single.leaves, 1);
      expect(find.text('No answer'), findsOneWidget);
    });

    testWidgets('an answered call keeps going after the ring', (tester) async {
      rust.client.directRing = r'$ours';
      await call(tester);
      media.single.others.add(bob);
      media.single.notifyListeners();
      await tester.pump(CallController.ringFor * 2);
      expect(CallController.current.value, isNotNull);
      final heartbeats = rust.client.calls.single.heartbeats;
      expect(
        heartbeats,
        greaterThanOrEqualTo(12),
        reason: 'the app says it is there, every 5 s',
      );
      await CallController.current.value!.hangUp();
      await settle(tester);
      await tester.pump(CallController.heartbeatEvery * 2);
      expect(
        rust.client.calls.single.heartbeats,
        heartbeats,
        reason: 'no more heartbeats after hanging up',
      );
    });

    testWidgets('group calls go on when everyone else left', (tester) async {
      await call(tester); // not direct
      media.single.others.add(bob);
      media.single.notifyListeners();
      await settle(tester);
      media.single.others.clear();
      media.single.notifyListeners();
      await tester.pump(CallController.aloneGrace * 2);
      expect(CallController.current.value, isNotNull);
      await CallController.current.value!.hangUp();
      await settle(tester);
    });
  });

  group('incoming', () {
    CallRing ring({
      String id = r'$ring',
      bool video = false,
      int inMs = 30000,
    }) => CallRing(
      declined: false,
      rejected: false,
      eventId: id,
      roomId: '!family:example.org',
      roomName: 'Family',
      senderId: '@bob:example.org',
      senderName: 'Bob',
      video: video,
      expiresAt: BigInt.from(DateTime.now().millisecondsSinceEpoch + inMs),
    );
    final card = find.byKey(const ValueKey('incoming-call'));

    CallNotice notice(CallNoticeAction action, {String id = r'$ring'}) =>
        CallNotice(
          roomId: '!family:example.org',
          eventId: id,
          roomName: 'Family',
          senderId: '@bob:example.org',
          senderName: 'Bob',
          video: true,
          expiresAt: DateTime.now().millisecondsSinceEpoch + 30000,
          action: action,
        );

    testWidgets('tapping the call notification shows the ringing card', (
      tester,
    ) async {
      await home(tester);
      notificationsShown.onCall!(notice(CallNoticeAction.open));
      await settle(tester);
      expect(card, findsOneWidget);
      expect(ringing, 1);

      rust.client.rings.add(ring());
      await settle(tester);
      expect(ringing, 1, reason: 'by sync too, it rings once');
      await tester.tap(find.byKey(const ValueKey('decline-call')));
      await settle(tester);
    });

    testWidgets('Answer in the notification joins at once', (tester) async {
      await home(tester);
      notificationsShown.onCall!(notice(CallNoticeAction.answer));
      await settle(tester);
      await settle(tester);
      expect(card, findsNothing);
      expect(rust.client.calls.single.video, isTrue);
      expect(find.text('You'), findsOneWidget, reason: 'the call screen');
      await hangUp(tester);
    });

    testWidgets('Decline in the notification declines, back to before', (
      tester,
    ) async {
      await home(tester);
      notificationsShown.onCall!(notice(CallNoticeAction.decline));
      await settle(tester);
      expect(card, findsNothing);
      expect(rust.client.declinedRings, [r'$ring']);
      expect(toBackground, 1);
    });

    testWidgets('over the lock screen: the whole screen, unlock to answer', (
      tester,
    ) async {
      locked = true;
      await home(tester);
      rust.client.rings.add(ring(video: true));
      await settle(tester);
      expect(
        tester.getSize(card),
        tester.view.physicalSize / tester.view.devicePixelRatio,
        reason: 'nothing of the chats shows',
      );
      expect(overLock, [true]);

      unlocks = false;
      await tester.tap(find.byKey(const ValueKey('accept-call')));
      await settle(tester);
      expect(card, findsOneWidget, reason: 'not unlocked: still ringing');
      expect(rust.client.calls, isEmpty);

      unlocks = true;
      await tester.tap(find.byKey(const ValueKey('accept-call')));
      await settle(tester);
      expect(rust.client.calls, hasLength(1));
      expect(overLock, [true, false]);
      await hangUp(tester);
    });

    testWidgets('a ring that ends lets go of the lock screen', (tester) async {
      locked = true;
      await home(tester);
      rust.client.rings.add(ring(inMs: 1000));
      await settle(tester);
      expect(overLock, [true]);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(card, findsNothing);
      expect(overLock, [true, false]);
    });

    testWidgets('answering joins the call', (tester) async {
      await home(tester);
      rust.client.rings.add(ring(video: true));
      await settle(tester);
      expect(card, findsOneWidget);
      expect(find.text('Bob'), findsOneWidget);
      expect(ringing, 1, reason: 'it rings');
      await tester.tap(find.byKey(const ValueKey('accept-call')));
      await settle(tester);
      expect(card, findsNothing);
      expect(ringing, 0, reason: 'answering silences it');
      expect(rust.client.calls.single.video, isTrue);
      expect(find.text('You'), findsOneWidget, reason: 'the call screen');
      await hangUp(tester);
    });

    testWidgets('declining tells the others', (tester) async {
      await home(tester);
      rust.client.rings.add(ring());
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('decline-call')));
      await settle(tester);
      expect(card, findsNothing);
      expect(rust.client.declinedRings, [r'$ring']);
      expect(rust.client.calls, isEmpty);
    });

    testWidgets('stops when handled elsewhere or over', (tester) async {
      await home(tester);
      rust.client.rings.add(ring());
      await settle(tester);
      rust.client.rings.add(
        CallRing(
          declined: true,
          rejected: false,
          eventId: r'$ring',
          roomId: '',
          roomName: '',
          senderId: '',
          senderName: '',
          video: false,
          expiresAt: BigInt.zero,
        ),
      );
      await settle(tester);
      expect(card, findsNothing, reason: 'declined on another device');

      rust.client.rings.add(ring(id: r'$2'));
      await settle(tester);
      rust.client.callMembers.add(['@bob:example.org']);
      await settle(tester);
      expect(card, findsOneWidget);
      rust.client.callMembers.add([rust.client.userId()]);
      await settle(tester);
      expect(card, findsNothing, reason: 'answered on another device');

      rust.client.rings.add(ring(id: r'$3'));
      await settle(tester);
      rust.client.callMembers.add(['@bob:example.org']);
      await settle(tester);
      rust.client.callMembers.add([]);
      await settle(tester);
      expect(card, findsNothing, reason: 'the caller hung up');

      rust.client.rings.add(ring(id: r'$4', inMs: 2000));
      await settle(tester);
      expect(card, findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(card, findsNothing, reason: 'rang out');
      expect(ringing, 0);
    });
  });

  test('the chime is a valid, loopable WAV', () {
    final wav = chimeWav();
    expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
    expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    final data = ByteData.sublistView(wav);
    expect(data.getUint32(40, Endian.little), wav.length - 44);
    // Silent at the loop point: no click when it starts over.
    expect(data.getInt16(wav.length - 2, Endian.little).abs(), lessThan(50));
  });

  test('LiveKit identities map to Matrix users', () {
    expect(userIdOf('@bob:example.org:DEVICE'), '@bob:example.org');
    expect(userIdOf('@bob:example.org'), '@bob:example.org');
  });
}
