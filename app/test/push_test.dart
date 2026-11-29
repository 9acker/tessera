import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/notifications.dart';
import 'package:tessera/state/notifications.dart';
import 'package:tessera/state/push.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

class FakeDistributor implements PushDistributor {
  late void Function(String) newEndpoint;
  late void Function() unregistered;
  late void Function(Uint8List) message;
  bool installed = true;
  int registrations = 0;
  int unregistrations = 0;

  @override
  Future<void> initialize({
    required void Function(String endpoint) onNewEndpoint,
    required void Function() onUnregistered,
    required void Function(Uint8List message) onMessage,
  }) async {
    newEndpoint = onNewEndpoint;
    unregistered = onUnregistered;
    message = onMessage;
  }

  @override
  Future<bool> register() async {
    registrations++;
    return installed;
  }

  @override
  Future<void> unregister() async => unregistrations++;
}

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

late Directory dataDir;
late SessionController session;
late FakeDistributor distributor;

Future<void> loggedIn(WidgetTester tester) async {
  rust.onRestore = () async => rust.client;
  session = SessionController(dataDir: () async => dataDir.path);
  distributor = FakeDistributor();
  await PushService(session, distributor: distributor).start();
  await tester.pumpWidget(TesseraApp(session: session));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([room('Family', id: '!family:example.org')]);
  await settle(tester);
}

NewNotification note(String body) => NewNotification(
  roomId: '!family:example.org',
  eventId: r'$pushed',
  roomName: 'Family',
  isDirect: false,
  senderId: '@bob:example.org',
  senderName: 'Bob',
  body: body,
  isMention: false,
  isNoisy: false,
  isInvite: false,
  timestamp: BigInt.zero,
);

void main() {
  setUp(() {
    rust = installFakeRust();
    dataDir = Directory.systemTemp.createTempSync('tessera-push');
  });
  tearDown(() => dataDir.deleteSync(recursive: true));

  testWidgets('a new endpoint is registered through its own gateway', (
    tester,
  ) async {
    await loggedIn(tester);
    expect(distributor.registrations, 1);
    distributor.newEndpoint('https://ntfy.example.org/upAbC?up=1');
    await settle(tester);
    expect(rust.client.pushers.single, (
      'https://ntfy.example.org/upAbC?up=1',
      'https://ntfy.example.org/_matrix/push/v1/notify',
    ));

    // A changed endpoint replaces the old pusher.
    distributor.newEndpoint('https://ntfy.example.org/upXyZ?up=1');
    await settle(tester);
    expect(rust.client.removedPushers, ['https://ntfy.example.org/upAbC?up=1']);
    expect(rust.client.pushers.last.$1, 'https://ntfy.example.org/upXyZ?up=1');
  });

  testWidgets('pushes are shown, once even if sync brings them too', (
    tester,
  ) async {
    await loggedIn(tester);
    rust.client.onPush = (payload) =>
        jsonDecode(payload)['notification']['event_id'] == r'$pushed'
        ? note('Dinner at 7?')
        : null;
    final payload = utf8.encode(
      jsonEncode({
        'notification': {
          'room_id': '!family:example.org',
          'event_id': r'$pushed',
        },
      }),
    );
    distributor.message(Uint8List.fromList(payload));
    await settle(tester);
    final id = NotificationController.idFor('!family:example.org');
    expect(notificationsShown.showing[id]?.body, 'Bob: Dinner at 7?');

    notificationsShown.showing.clear();
    rust.client.notifications.add(note('Dinner at 7?'));
    await settle(tester);
    expect(
      notificationsShown.showing,
      isEmpty,
      reason: 'already shown by push',
    );
  });

  testWidgets('logging out stops the pushes', (tester) async {
    await loggedIn(tester);
    distributor.newEndpoint('https://ntfy.example.org/upAbC?up=1');
    await settle(tester);
    await tester.runAsync(session.logout);
    await settle(tester);
    expect(rust.client.removedPushers, ['https://ntfy.example.org/upAbC?up=1']);
    expect(distributor.unregistrations, 1);
    expect(File('${dataDir.path}/push.json').existsSync(), isFalse);
  });

  testWidgets('without a distributor app, the user can be told', (
    tester,
  ) async {
    rust.onRestore = () async => rust.client;
    session = SessionController(dataDir: () async => dataDir.path);
    distributor = FakeDistributor()..installed = false;
    final push = PushService(session, distributor: distributor);
    await push.start();
    await tester.pumpWidget(TesseraApp(session: session));
    await session.restore();
    await settle(tester);
    expect(push.missingDistributor.value, isTrue);
    expect(rust.client.pushers, isEmpty);
  });
}
