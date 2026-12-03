import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/security.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 100));
}

const unconfirmed = 'Confirm it’s you to read your older messages.';

/// Signed in (restored, or by password with [freshLogin]) with [status].
Future<void> signedIn(
  WidgetTester tester,
  SecurityInfo status, {
  bool freshLogin = false,
}) async {
  tester.view.physicalSize = const Size(500, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  if (freshLogin) {
    session.status = SessionStatus.loggedOut;
    await tester.pump();
    await session.login(server: 'example.org', user: 'alice', password: 'pw');
  } else {
    rust.onRestore = () async => rust.client;
    await session.restore();
  }
  await settle(tester);
  rust.client.rooms.add([room('Family')]);
  rust.client.security.add(status);
  await settle(tester);
}

final needsKey = securityInfo(
  verified: false,
  recovery: RecoveryState.needsKey,
);
final confirmed = securityInfo(verified: true, recovery: RecoveryState.ready);

void main() {
  setUp(() => rust = installFakeRust());

  group('prompting', () {
    testWidgets('an unconfirmed session shows a banner that can be dismissed', (
      tester,
    ) async {
      await signedIn(tester, needsKey);
      expect(find.text(unconfirmed), findsOneWidget);
      expect(
        find.text('Confirm it’s you'),
        findsNothing,
        reason: 'restored sessions are not interrupted',
      );
      await tester.tap(find.byTooltip('Dismiss'));
      await settle(tester);
      expect(find.text(unconfirmed), findsNothing);
    });

    testWidgets('a confirmed session shows nothing', (tester) async {
      await signedIn(tester, confirmed);
      expect(find.text(unconfirmed), findsNothing);
      expect(find.textContaining('Set up recovery'), findsNothing);
    });

    testWidgets(
      'right after signing in, the confirmation opens by itself once',
      (tester) async {
        await signedIn(tester, needsKey, freshLogin: true);
        expect(find.text('Confirm it’s you'), findsOneWidget);
        await tester.tap(find.text('Not now'));
        await settle(tester);
        expect(find.text('Confirm it’s you'), findsNothing);
        // Status updates later don't reopen it.
        rust.client.security.add(
          securityInfo(verified: false, recovery: RecoveryState.needsKey),
        );
        await settle(tester);
        expect(find.text('Confirm it’s you'), findsNothing);
        expect(find.text(unconfirmed), findsOneWidget);
      },
    );

    testWidgets('options depend on what the account has', (tester) async {
      rust.client.otherSessions = false;
      await signedIn(
        tester,
        securityInfo(verified: false, recovery: RecoveryState.notSetUp),
      );
      await tester.tap(find.text('Confirm'));
      await settle(tester);
      expect(find.text('Use another device'), findsNothing);
      expect(find.text('Enter recovery key'), findsNothing);
      expect(
        find.textContaining('There’s no other device or recovery key'),
        findsOneWidget,
      );
    });

    testWidgets('confirming elsewhere closes the screen', (tester) async {
      await signedIn(tester, needsKey);
      await tester.tap(find.text('Confirm'));
      await settle(tester);
      expect(find.text('Confirm it’s you'), findsOneWidget);
      rust.client.security.add(confirmed);
      await settle(tester);
      await settle(tester); // the route's exit animation
      expect(find.text('Confirm it’s you'), findsNothing);
    });
  });

  group('recovery key', () {
    Future<void> openKeyScreen(WidgetTester tester) async {
      await signedIn(tester, needsKey);
      await tester.tap(find.text('Confirm'));
      await settle(tester);
      await tester.tap(find.text('Enter recovery key'));
      await settle(tester);
    }

    testWidgets('a wrong key is explained and can be retried', (tester) async {
      await openKeyScreen(tester);
      await tester.enterText(find.byType(TextField), 'EsTj 3yST nope');
      await tester.tap(find.text('Continue'));
      await settle(tester);
      expect(
        find.text('That recovery key or passphrase doesn\'t match'),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField), ' EsTj 3yST y93F ');
      await tester.tap(find.text('Continue'));
      await settle(tester);
      expect(rust.client.recoverAttempts.last, ' EsTj 3yST y93F ');
      expect(find.text('Enter your recovery key'), findsNothing);
      expect(find.textContaining('This device is confirmed'), findsOneWidget);
    });

    testWidgets('the key is hidden until shown', (tester) async {
      await openKeyScreen(tester);
      expect(
        tester.widget<TextField>(find.byType(TextField)).obscureText,
        isTrue,
      );
      await tester.tap(find.byTooltip('Show'));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).obscureText,
        isFalse,
      );
    });
  });

  group('another device', () {
    Future<FakeVerification> start(WidgetTester tester) async {
      await signedIn(tester, needsKey);
      await tester.tap(find.text('Confirm'));
      await settle(tester);
      await tester.tap(find.text('Use another device'));
      await settle(tester);
      return rust.client.lastOutgoing!;
    }

    testWidgets('emoji match: confirm, then done', (tester) async {
      final v = await start(tester);
      expect(find.text('Check your other device'), findsOneWidget);

      v.step(VerificationStage.compare, emojis: sevenEmoji);
      await settle(tester);
      expect(find.text('Do these emoji match?'), findsOneWidget);
      for (final e in sevenEmoji) {
        expect(find.text(e.name), findsOneWidget);
      }
      await tester.tap(find.text('They match'));
      await settle(tester);
      expect(v.calls, ['confirm']);

      v.step(VerificationStage.confirmed);
      await settle(tester);
      expect(find.text('Almost there'), findsOneWidget);
      v.step(VerificationStage.done);
      await settle(tester);
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.text('Chats'), findsOneWidget);
      expect(find.textContaining('This device is confirmed'), findsOneWidget);
      expect(v.calls, [
        'confirm',
      ], reason: 'finished verifications are not cancelled');
    });

    testWidgets('emoji mismatch reports it', (tester) async {
      final v = await start(tester);
      v.step(VerificationStage.compare, emojis: sevenEmoji);
      await settle(tester);
      await tester.tap(find.text('They don’t match'));
      await settle(tester);
      expect(v.calls, ['mismatch']);
      v.step(
        VerificationStage.cancelled,
        reason: 'The short auth strings don\'t match',
      );
      await settle(tester);
      expect(find.text('Not confirmed'), findsOneWidget);
      expect(find.text('The short auth strings don\'t match'), findsOneWidget);
    });

    testWidgets('a hint shows when the other device takes long', (
      tester,
    ) async {
      final v = await start(tester);
      expect(find.textContaining('Still nothing'), findsNothing);
      await tester.pump(const Duration(seconds: 41));
      expect(find.textContaining('Still nothing'), findsOneWidget);
      v.step(VerificationStage.compare, emojis: sevenEmoji);
      await settle(tester);
      expect(
        find.textContaining('Still nothing'),
        findsNothing,
        reason: 'a new step starts the wait over',
      );
    });

    testWidgets('going back mid-way cancels on the other device too', (
      tester,
    ) async {
      final v = await start(tester);
      v.step(VerificationStage.compare, emojis: sevenEmoji);
      await settle(tester);
      await tester.pageBack();
      await settle(tester);
      expect(v.calls, ['cancel']);
    });
  });

  testWidgets('requests from another device open wherever the user is', (
    tester,
  ) async {
    await signedIn(tester, confirmed);
    final v = FakeVerification();
    rust.client.verificationRequests.add(v);
    await settle(tester);
    v.step(VerificationStage.incoming);
    await settle(tester);
    expect(find.text('Confirm your other device?'), findsOneWidget);
    await tester.tap(find.text('Accept'));
    await settle(tester);
    expect(v.calls, ['accept']);
  });

  testWidgets(
    'accounts without recovery can create a key, and must confirm saving it',
    (tester) async {
      await signedIn(
        tester,
        securityInfo(verified: true, recovery: RecoveryState.notSetUp),
      );
      expect(
        find.text('Set up recovery so you never lose your messages.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Set up'));
      await settle(tester);
      await tester.tap(find.text('Create recovery key'));
      await settle(tester);
      expect(rust.client.recoveryEnabled, 1);
      expect(find.textContaining('EsTj 3yST'), findsOneWidget);

      final done = find.widgetWithText(FilledButton, 'Done');
      expect(tester.widget<FilledButton>(done).onPressed, isNull);
      await tester.tap(find.text('I’ve saved my recovery key'));
      await tester.pump();
      expect(tester.widget<FilledButton>(done).onPressed, isNotNull);
    },
  );

  testWidgets('after confirming with another device the banner goes away', (
    tester,
  ) async {
    await signedIn(tester, needsKey);
    expect(find.text(unconfirmed), findsOneWidget);
    // Confirmed, but the other device didn't share the backup key.
    rust.client.security.add(
      securityInfo(verified: true, recovery: RecoveryState.needsKey),
    );
    await settle(tester);
    expect(find.text(unconfirmed), findsNothing);
    expect(
      find.text('Enter your recovery key to finish setting up message backup.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Enter key'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'EsTj 3yST y93F');
    await tester.tap(find.text('Continue'));
    await settle(tester);
    rust.client.security.add(confirmed);
    await settle(tester);
    expect(find.textContaining('recovery key'), findsNothing);
    expect(
      find.text('Your message backup is set up on this device.'),
      findsOneWidget,
    );
  });
}
