import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/src/rust/api/notifications.dart';
import 'package:tessera/state/notifications.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

final family = room('Family', id: '!family:example.org');
final carol = room('Carol', id: '!carol:example.org', direct: true);

Future<void> home(WidgetTester tester, {List<ChatListEntry>? rooms}) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(session: session));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add(rooms ?? [family, carol]);
  await settle(tester);
}

var _events = 0;

NewNotification note(
  String roomId,
  String body, {
  String sender = 'Bob',
  String roomName = 'Family',
  bool direct = false,
  bool invite = false,
  bool mention = false,
  bool call = false,
}) => NewNotification(
  roomId: roomId,
  eventId: invite ? null : 'event-${_events++}', // each one new
  roomName: roomName,
  isDirect: direct,
  senderId: '@bob:example.org',
  senderName: sender,
  body: body,
  isMention: mention,
  isNoisy: false,
  isInvite: invite,
  isCall: call,
  timestamp: BigInt.zero,
);

Future<void> arrives(WidgetTester tester, NewNotification n) async {
  rust.client.notifications.add(n);
  await settle(tester);
}

({String title, String body, String roomId, bool sound})? shownFor(
  String roomId,
) => notificationsShown.showing[NotificationController.idFor(roomId)];

void main() {
  setUp(() => rust = installFakeRust());

  testWidgets('one notification per chat, with its latest messages', (
    tester,
  ) async {
    await home(tester);
    await arrives(tester, note('!family:example.org', 'Dinner at 7?'));
    await arrives(
      tester,
      note('!family:example.org', 'Bring dessert', sender: 'Dana'),
    );
    await arrives(
      tester,
      note(
        '!carol:example.org',
        'ok!',
        sender: 'Carol',
        roomName: 'Carol',
        direct: true,
      ),
    );
    expect(notificationsShown.showing, hasLength(2));
    final f = shownFor('!family:example.org')!;
    expect(f.title, 'Family');
    expect(f.body, 'Bob: Dinner at 7?\nDana: Bring dessert');
    expect(f.sound, isFalse);
    final c = shownFor('!carol:example.org')!;
    expect(
      (c.title, c.body),
      ('Carol', 'ok!'),
      reason: 'direct chats skip the name',
    );

    await arrives(
      tester,
      note('!family:example.org', '@you look', mention: true),
    );
    expect(
      shownFor('!family:example.org')!.sound,
      isTrue,
      reason: 'mentions ring',
    );
  });

  testWidgets('opening a chat removes its notification; open chats get none', (
    tester,
  ) async {
    await home(tester);
    await arrives(tester, note('!family:example.org', 'Dinner at 7?'));
    await tester.tap(find.text('Family'));
    await settle(tester);
    expect(shownFor('!family:example.org'), isNull);

    await arrives(tester, note('!family:example.org', 'Hello?'));
    expect(shownFor('!family:example.org'), isNull, reason: 'it is on screen');

    // The window loses focus: the open chat notifies again.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await arrives(tester, note('!family:example.org', 'Anyone?'));
    expect(shownFor('!family:example.org')!.body, 'Bob: Anyone?');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(shownFor('!family:example.org'), isNull, reason: 'seen on return');
  });

  testWidgets('calls ringing in the open app get no notification', (
    tester,
  ) async {
    await home(tester);
    await arrives(
      tester,
      note('!family:example.org', '📞 Incoming call', call: true),
    );
    expect(shownFor('!family:example.org'), isNull, reason: 'the card rings');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await arrives(
      tester,
      note('!family:example.org', '📞 Incoming call', call: true),
    );
    expect(shownFor('!family:example.org'), isNotNull, reason: 'in background');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
  });

  testWidgets('clicking a notification opens its chat', (tester) async {
    await home(tester);
    await arrives(tester, note('!carol:example.org', 'ok!', direct: true));
    notificationsShown.onOpen!('!carol:example.org');
    await settle(tester);
    expect(rust.client.timelines.keys, contains('!carol:example.org'));
    expect(shownFor('!carol:example.org'), isNull);
  });

  testWidgets('invitations notify and open the invitation', (tester) async {
    final party = room('Party', id: '!party:example.org', invite: true);
    await home(tester, rooms: [family, party]);
    await arrives(
      tester,
      note(
        '!party:example.org',
        'invited you',
        roomName: 'Party',
        invite: true,
      ),
    );
    expect(shownFor('!party:example.org')!.body, 'Bob invited you');
    notificationsShown.onOpen!('!party:example.org');
    await settle(tester);
    await settle(tester); // opens in the frame after, then loads who invited
    expect(find.text('Bob invited you.'), findsOneWidget);
  });
}
