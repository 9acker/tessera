import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/src/rust/api/notifications.dart';
import 'package:tessera/state/appearance.dart';
import 'package:tessera/state/notifications.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/state/share.dart';

import 'fake_rust.dart';

late FakeRust rust;
late Directory base;

Future<Accounts> open() =>
    Accounts.open(appearance: Appearance(), base: base.path);

Map<String, Object?> saved() =>
    jsonDecode(File('${base.path}/accounts.json').readAsStringSync())
        as Map<String, Object?>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    rust = installFakeRust();
    base = Directory.systemTemp.createTempSync('tessera-accounts');
  });
  tearDown(() => base.deleteSync(recursive: true));

  test('a fresh install has one account in the old folder', () async {
    final accounts = await open();
    expect(accounts.all, hasLength(1));
    expect(await accounts.active.dataDir(), '${base.path}/account');
  });

  test('restores every saved account, the saved one is active', () async {
    File('${base.path}/accounts.json').writeAsStringSync(
      jsonEncode({
        'accounts': ['account', 'accounts/b'],
        'active': 'accounts/b',
      }),
    );
    final restored = <String>[];
    rust.onRestoreIn = (dir) async {
      restored.add(dir);
      return FakeClient();
    };
    final accounts = await open();
    await accounts.restore();
    expect(
      restored,
      unorderedEquals(['${base.path}/account', '${base.path}/accounts/b']),
    );
    expect(await accounts.active.dataDir(), '${base.path}/accounts/b');
    expect(
      accounts.all.map((s) => s.status),
      everyElement(SessionStatus.loggedIn),
    );
    expect(accounts.all.map((s) => (s.client! as FakeClient).syncStarts), [
      1,
      1,
    ]);
  });

  test('a test account in the base folder moves into account/', () async {
    File('${base.path}/session.json').writeAsStringSync('{}');
    Directory('${base.path}/store').createSync();
    final accounts = await open();
    expect(await accounts.active.dataDir(), '${base.path}/account');
    expect(File('${base.path}/account/session.json').existsSync(), isTrue);
    expect(Directory('${base.path}/account/store').existsSync(), isTrue);
    expect(File('${base.path}/session.json').existsSync(), isFalse);
  });

  test('signing out drops the account, the last one stays', () async {
    File('${base.path}/accounts.json').writeAsStringSync(
      jsonEncode({
        'accounts': ['account', 'accounts/b'],
        'active': 'accounts/b',
      }),
    );
    rust.onRestoreIn = (_) async => FakeClient();
    final accounts = await open();
    await accounts.restore();
    final [first, second] = accounts.all;

    await second.logout();
    expect(accounts.all, [first]);
    expect(accounts.active, first);
    expect(saved(), {
      'accounts': ['account'],
      'active': 'account',
    });

    await first.logout();
    expect(accounts.all, [first]);
    expect(first.status, SessionStatus.loggedOut);
  });

  test('switching is remembered', () async {
    File('${base.path}/accounts.json').writeAsStringSync(
      jsonEncode({
        'accounts': ['account', 'accounts/b'],
        'active': 'account',
      }),
    );
    final accounts = await open();
    await accounts.activate(accounts.all.last);
    expect(saved()['active'], 'accounts/b');
  });

  group('in the app', () {
    late Accounts accounts;
    late FakeClient alice;

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> start(WidgetTester tester) async {
      alice = FakeClient();
      rust.onRestore = () async => alice;
      accounts = Accounts.single(
        SessionController(dataDir: () async => '/tmp/tessera-test'),
        create: (dir) => SessionController(dataDir: () async => '/tmp/$dir'),
      );
      await tester.pumpWidget(TesseraApp(accounts: accounts));
      await accounts.restore();
      await settle(tester);
    }

    Future<void> addAccount(WidgetTester tester, FakeClient client) async {
      rust.onLogin = (_, _, _) async => client;
      await tester.tap(find.byKey(const ValueKey('accounts')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('add-account')));
      await settle(tester);
      expect(find.text('Add an account'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Username'),
        client.id,
      );
      await tester.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
      await tester.tap(find.text('Sign in'));
      await settle(tester);
    }

    testWidgets('another account is added and both sync', (tester) async {
      await start(tester);
      final bob = FakeClient(id: '@bob:example.org', name: 'Bob');
      await addAccount(tester, bob);
      expect(accounts.all, hasLength(2));
      expect(accounts.active.client, bob);
      expect(find.text('Chats'), findsOneWidget);
      expect(alice.syncStarts, 1);
      expect(bob.syncStarts, 1);

      // News on Alice's account shows as a dot on Bob's switcher.
      alice.rooms.add([room('Family', unread: 2)]);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('accounts')));
      await settle(tester);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Bob'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);

      await tester.tap(find.text('Alice'));
      await settle(tester);
      expect(accounts.active.client, alice);
    });

    testWidgets('adding can be cancelled', (tester) async {
      await start(tester);
      await tester.tap(find.byKey(const ValueKey('accounts')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('add-account')));
      await settle(tester);
      await tester.tap(find.byType(CloseButton));
      await settle(tester);
      expect(accounts.adding, isNull);
      expect(find.text('Chats'), findsOneWidget);
    });

    testWidgets('the same account twice is refused', (tester) async {
      await start(tester);
      final again = FakeClient();
      await addAccount(tester, again);
      expect(
        find.text('You are already signed in as @alice:example.org.'),
        findsOneWidget,
      );
      expect(again.logouts, 1);
      expect(accounts.all, hasLength(1));
    });

    NewNotification note(String sender, String event) => NewNotification(
      roomId: '!family:example.org',
      eventId: event,
      roomName: 'Family',
      isDirect: false,
      senderId: sender,
      senderName: 'Someone',
      body: 'hi',
      isMention: false,
      isNoisy: false,
      isInvite: false,
      isCall: false,
      callVideo: false,
      callExpiresAt: BigInt.zero,
      timestamp: BigInt.zero,
    );

    testWidgets('a notification of another account switches to it', (
      tester,
    ) async {
      await start(tester);
      final bob = FakeClient(id: '@bob:example.org', name: 'Bob');
      await addAccount(tester, bob);
      await tester.tap(find.byKey(const ValueKey('accounts')));
      await settle(tester);
      await tester.tap(find.text('Alice'));
      await settle(tester);
      expect(accounts.active.client, alice);

      bob.notifications.add(note('@carol:example.org', r'$1'));
      await settle(tester);
      final id = NotificationController.idFor(
        '@bob:example.org',
        '!family:example.org',
      );
      expect(notificationsShown.accounts[id], '@bob:example.org');

      notificationsShown.onOpen!('@bob:example.org', '!family:example.org');
      await settle(tester);
      expect(accounts.active.client, bob);
      // The chat opens once Bob's list has it.
      bob.rooms.add([room('Family', id: '!family:example.org')]);
      await settle(tester);
      await settle(tester);
      expect(bob.timelines.keys, contains('!family:example.org'));
    });

    testWidgets('own accounts do not notify each other, shared chats once', (
      tester,
    ) async {
      await start(tester);
      final bob = FakeClient(id: '@bob:example.org', name: 'Bob');
      await addAccount(tester, bob);

      bob.notifications.add(note('@alice:example.org', r'$own'));
      await settle(tester);
      expect(notificationsShown.showing, isEmpty);

      alice.notifications.add(note('@carol:example.org', r'$shared'));
      bob.notifications.add(note('@carol:example.org', r'$shared'));
      await settle(tester);
      expect(notificationsShown.showing, hasLength(1));
    });

    testWidgets('sharing can move to another account', (tester) async {
      SharedFiles.pending.value = null;
      addTearDown(() => SharedFiles.pending.value = null);
      await start(tester);
      final bob = FakeClient(id: '@bob:example.org', name: 'Bob');
      await addAccount(tester, bob);
      await tester.tap(find.byKey(const ValueKey('accounts')));
      await settle(tester);
      await tester.tap(find.text('Alice'));
      await settle(tester);
      alice.rooms.add([room('Family', id: '!family:example.org')]);
      await settle(tester);

      SharedFiles.pending.value = const Shared(text: 'https://example.org/a');
      await settle(tester);
      await settle(tester);
      expect(find.text('Send link to…'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Family'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pick-account')));
      await settle(tester);
      expect(find.byKey(const ValueKey('add-account')), findsNothing);
      await tester.tap(find.text('Bob'));
      await settle(tester);
      expect(accounts.active.client, bob);
      bob.rooms.add([room('Work', id: '!work:example.org')]);
      await settle(tester);
      await settle(tester);

      expect(find.text('Send link to…'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Family'), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, 'Work'));
      await settle(tester);
      await settle(tester);
      expect(bob.timelines.keys, contains('!work:example.org'));
      expect(alice.timelines, isEmpty);
      expect(SharedFiles.pending.value, isNull);
    });
  });
}
