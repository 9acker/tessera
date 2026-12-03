import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/screens/settings_screen.dart';
import 'package:tessera/app.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

/// Like pumpAndSettle, but tolerates the chat list's endless loading spinner.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

SessionController newSession() =>
    SessionController(dataDir: () async => '/tmp/tessera-test');

Future<SessionController> pumpApp(
  WidgetTester tester, {
  bool restore = true,
}) async {
  final session = newSession();
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  if (restore) await session.restore();
  await settle(tester);
  return session;
}

Future<void> signIn(WidgetTester tester, String user, String password) async {
  await tester.enterText(find.widgetWithText(TextField, 'Username'), user);
  await tester.enterText(find.widgetWithText(TextField, 'Password'), password);
  await tester.tap(find.text('Sign in'));
  await settle(tester);
}

void main() {
  setUp(() => rust = installFakeRust());

  group('startup', () {
    testWidgets('shows the login screen when nobody is logged in', (
      tester,
    ) async {
      await pumpApp(tester);
      expect(find.text('Welcome to Tessera'), findsOneWidget);
    });

    testWidgets('a stored session goes straight to the chat list', (
      tester,
    ) async {
      rust.onRestore = () async => rust.client;
      await pumpApp(tester);
      expect(find.text('Chats'), findsOneWidget);
      expect(rust.client.syncStarts, 1);
    });

    testWidgets('a lost connection shows a bar until it is back', (
      tester,
    ) async {
      rust.onRestore = () async => rust.client;
      await pumpApp(tester);
      final bar = find.text('No connection to the server · trying again');
      rust.client.online.add(false);
      await tester.pump(const Duration(seconds: 1));
      rust.client.online.add(true);
      await tester.pump(const Duration(seconds: 5));
      expect(bar, findsNothing, reason: 'a short drop shows nothing');

      rust.client.online.add(false);
      await tester.pump(const Duration(seconds: 4));
      expect(bar, findsOneWidget);
      rust.client.online.add(true);
      await tester.pump();
      expect(bar, findsNothing);
    });

    testWidgets('a broken stored session falls back to login', (tester) async {
      rust.onRestore = () =>
          Future.error(rustError('corrupt session file', 'EOF'));
      await pumpApp(tester);
      expect(find.text('Welcome to Tessera'), findsOneWidget);
    });
  });

  group('login', () {
    testWidgets('does nothing without username and password', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Sign in'));
      await settle(tester);
      expect(rust.logins, isEmpty);
    });

    testWidgets('uses the default server for a bare username', (tester) async {
      await pumpApp(tester);
      await signIn(tester, 'alice', 'hunter2');
      expect(rust.logins.single, (
        server: 'matrix.org',
        user: 'alice',
        password: 'hunter2',
      ));
      expect(find.text('Chats'), findsOneWidget);
    });

    testWidgets('a full Matrix ID picks its own server', (tester) async {
      await pumpApp(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Username'),
        '@alice:example.org',
      );
      await tester.pump();
      expect(find.text('Server: example.org'), findsOneWidget);
      await signIn(tester, '@alice:example.org', 'pw');
      expect(rust.logins.single.server, 'example.org');
    });

    testWidgets('a custom server can be entered', (tester) async {
      await pumpApp(tester);
      await tester.tap(find.text('Server: matrix.org'));
      await settle(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Server'),
        ' chat.example.com ',
      );
      await signIn(tester, 'alice', 'pw');
      expect(rust.logins.single.server, 'chat.example.com');
    });

    final errors = {
      'wrong password': (
        rustError(
          'login failed',
          '[403 / M_FORBIDDEN] Invalid username or password',
        ),
        'Wrong username or password.',
      ),
      'unreachable server': (
        rustError('could not reach the server', 'error sending request'),
        'Could not reach matrix.org.',
      ),
      'no sliding sync': (
        rustError(
          'this server does not support sliding sync, which Tessera requires',
          '',
        ),
        'matrix.org is too old for Tessera (no sliding sync).',
      ),
    };
    for (final MapEntry(key: name, value: (error, message)) in errors.entries) {
      testWidgets('explains: $name', (tester) async {
        rust.onLogin = (_, _, _) => Future.error(error);
        await pumpApp(tester);
        await signIn(tester, 'alice', 'pw');
        expect(find.text(message), findsOneWidget);
        expect(find.text('Welcome to Tessera'), findsOneWidget);
        // The button is usable again for a retry.
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNotNull,
        );
      });
    }
  });

  group('chat list', () {
    Future<SessionController> loggedIn(WidgetTester tester) async {
      rust.onRestore = () async => rust.client;
      return pumpApp(tester);
    }

    testWidgets('shows a spinner until the first update, then the rooms', (
      tester,
    ) async {
      await loggedIn(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      rust.client.rooms.add([
        room('Family', unread: 3),
        room('Bob', direct: true),
        room('', id: '!x:example.org'),
        room('Busy', unread: 150, mentions: 1),
        room('Party', invite: true),
      ]);
      await settle(tester);

      expect(find.text('Family'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('Direct message'), findsOneWidget);
      expect(find.text('Unnamed chat'), findsOneWidget);
      expect(find.text('99+'), findsOneWidget);
      expect(find.text('Invitation'), findsOneWidget);
    });

    testWidgets('updates replace the list', (tester) async {
      await loggedIn(tester);
      rust.client.rooms.add([room('Old')]);
      await settle(tester);
      rust.client.rooms.add([room('New')]);
      await settle(tester);
      expect(find.text('Old'), findsNothing);
      expect(find.text('New'), findsOneWidget);
    });

    testWidgets('empty account', (tester) async {
      await loggedIn(tester);
      rust.client.rooms.add([]);
      await settle(tester);
      expect(find.text('No chats yet'), findsOneWidget);
    });

    testWidgets('rebuilding does not restart the room subscription', (
      tester,
    ) async {
      final session = await loggedIn(tester);
      rust.client.rooms.add([room('Family')]);
      await settle(tester);

      // Anything that rebuilds the screen's parent (session changes today; theme,
      // locale or navigation later) must not resubscribe.
      session.notifyListeners();
      await settle(tester);

      expect(rust.client.watchCalls, 1);
      expect(find.text('Family'), findsOneWidget);
    });

    testWidgets('sign out returns to login and logs out in Rust', (
      tester,
    ) async {
      await loggedIn(tester);
      await tester.tap(find.byKey(const ValueKey('settings')));
      await settle(tester);
      expect(find.text('@alice:example.org'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Sign out'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await settle(tester);
      await tester.tap(find.text('Sign out'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
      await settle(tester);
      expect(find.text('Welcome to Tessera'), findsOneWidget);
      expect(rust.client.logouts, 1);
    });
  });
}
