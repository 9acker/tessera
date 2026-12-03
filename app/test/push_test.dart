import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/screens/settings_screen.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/notifications.dart';
import 'package:tessera/state/notifications.dart';
import 'package:tessera/state/push.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

class FakeDistributor implements PushDistributor {
  late void Function(String instance, String endpoint) newEndpointFor;
  late void Function(String instance) dropped;
  late void Function(String instance, Uint8List message) messageFor;
  bool available = true;
  String? chosen = 'io.heckel.ntfy';
  final used = <String>[];

  /// Instances registered / unregistered, in order.
  final registered = <String>[];
  final unregistered = <String>[];
  int get registrations => registered.length;
  int get unregistrations => unregistered.length;

  /// For the first account.
  void newEndpoint(String endpoint) => newEndpointFor('default', endpoint);
  void message(Uint8List m) => messageFor('default', m);

  @override
  Future<void> initialize({
    required void Function(String instance, String endpoint) onNewEndpoint,
    required void Function(String instance) onUnregistered,
    required void Function(String instance, Uint8List message) onMessage,
  }) async {
    newEndpointFor = onNewEndpoint;
    dropped = onUnregistered;
    messageFor = onMessage;
  }

  @override
  Future<bool> register(String instance) async {
    registered.add(instance);
    return available;
  }

  @override
  Future<void> unregister(String instance) async => unregistered.add(instance);

  @override
  Future<List<String>> installed() async =>
      available ? ['io.heckel.ntfy', 'org.example.push'] : [];

  @override
  Future<String?> current() async => available ? chosen : null;

  @override
  Future<void> use(String distributor) async {
    used.add(distributor);
    chosen = distributor;
  }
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
late Accounts accounts;
late FakeDistributor distributor;

Future<void> loggedIn(WidgetTester tester) async {
  rust.onRestore = () async => rust.client;
  session = SessionController(dataDir: () async => dataDir.path);
  accounts = Accounts.single(
    session,
    create: (dir) =>
        SessionController(dataDir: () async => '${dataDir.path}/$dir'),
  );
  distributor = FakeDistributor();
  await PushService(accounts, distributor: distributor).start();
  await tester.pumpWidget(TesseraApp(accounts: accounts));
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
  isCall: false,
  callVideo: false,
  callExpiresAt: BigInt.zero,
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

  testWidgets('notifications off removes the pusher; on brings it back', (
    tester,
  ) async {
    await loggedIn(tester);
    distributor.newEndpoint('https://ntfy.example.org/upAbC?up=1');
    await settle(tester);

    session.settings!.notifications = false;
    await settle(tester);
    expect(rust.client.removedPushers, ['https://ntfy.example.org/upAbC?up=1']);
    expect(distributor.unregistrations, 1);
    expect(
      File('${dataDir.path}/settings.json').existsSync(),
      isFalse,
      reason: 'tests keep settings in memory',
    );

    session.settings!.notifications = true;
    await settle(tester);
    expect(distributor.registrations, 2);
  });

  testWidgets('another push app can be chosen in the settings', (tester) async {
    await loggedIn(tester);
    await tester.tap(find.byKey(const ValueKey('settings')));
    await settle(tester);
    await tester.scrollUntilVisible(
      find.text('Push service'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('ntfy'), findsOneWidget);
    await tester.tap(find.text('Push service'));
    await settle(tester);
    await tester.tap(find.text('org.example.push'));
    await settle(tester);
    expect(distributor.used, ['org.example.push']);
    expect(find.text('org.example.push'), findsOneWidget);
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
    final id = NotificationController.idFor(
      '@alice:example.org',
      '!family:example.org',
    );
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
    accounts = Accounts.single(session);
    distributor = FakeDistributor()..available = false;
    final push = PushService(accounts, distributor: distributor);
    await push.start();
    await tester.pumpWidget(TesseraApp(accounts: accounts));
    await session.restore();
    await settle(tester);
    expect(push.missingDistributor.value, isTrue);
    expect(rust.client.pushers, isEmpty);
  });
  testWidgets('every account has its own registration and pusher', (
    tester,
  ) async {
    await loggedIn(tester);
    final alice = rust.client;
    final dave = FakeClient(id: '@dave:example.org', name: 'Dave');
    rust.onLogin = (_, _, _) async => dave;
    accounts.add();
    await tester.runAsync(
      () => accounts.adding!.login(
        server: 'example.org',
        user: 'dave',
        password: 'pw',
      ),
    );
    await settle(tester);
    final daves = distributor.registered.last;
    expect(distributor.registered, ['default', daves]);
    expect(daves, startsWith('accounts-'));

    distributor.newEndpoint('https://ntfy.example.org/upAlice?up=1');
    distributor.newEndpointFor(daves, 'https://ntfy.example.org/upDave?up=1');
    await settle(tester);
    expect(alice.pushers.single.$1, 'https://ntfy.example.org/upAlice?up=1');
    expect(dave.pushers.single.$1, 'https://ntfy.example.org/upDave?up=1');

    // A push for Dave is fetched by Dave's account.
    dave.onPush = (_) => note('For Dave');
    alice.onPush = (_) => fail('not for Alice');
    distributor.messageFor(daves, Uint8List.fromList(utf8.encode('{}')));
    await settle(tester);
    final id = NotificationController.idFor(
      '@dave:example.org',
      '!family:example.org',
    );
    expect(notificationsShown.showing[id]?.body, 'Bob: For Dave');

    // Signing Dave out leaves Alice's pushes alone.
    await tester.runAsync(accounts.active.logout);
    await settle(tester);
    expect(distributor.unregistered, [daves]);
    expect(dave.removedPushers, ['https://ntfy.example.org/upDave?up=1']);
    expect(alice.removedPushers, isEmpty);
  });
}
