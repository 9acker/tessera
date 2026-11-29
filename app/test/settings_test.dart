import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/account.dart';
import 'package:tessera/state/files.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;
late SessionController session;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> openSettings(WidgetTester tester) async {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(session: session));
  await session.restore();
  await settle(tester);
  await tester.tap(find.byKey(const ValueKey('settings')));
  await settle(tester);
}

void main() {
  setUp(() => rust = installFakeRust());

  testWidgets(
    'own name and picture can be changed; notifications switched off',
    (tester) async {
      final pick = FilePlatform.pickImage;
      addTearDown(() => FilePlatform.pickImage = pick);
      FilePlatform.pickImage = () async => '/photos/me.jpg';
      await openSettings(tester);
      expect(find.text('Alice'), findsOneWidget);

      await tester.tap(find.text('Alice'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Ally');
      await tester.tap(find.text('Save'));
      await settle(tester);
      expect(rust.client.displayNames, ['Ally']);
      expect(find.text('Ally'), findsOneWidget, reason: 'reloaded');

      await tester.tap(find.byKey(const ValueKey('change-picture')));
      await settle(tester);
      expect(rust.client.avatars, ['/photos/me.jpg']);

      await tester.tap(find.text('Notifications on this device'));
      await settle(tester);
      expect(session.settings!.notifications, isFalse);
      expect(session.notifications!.settings, same(session.settings));
    },
  );

  testWidgets('other sessions are signed out with the password', (
    tester,
  ) async {
    rust.client.accountSessions = const [
      AccountSession(
        deviceId: 'HERE',
        name: 'Tessera on Linux',
        isCurrent: true,
        verified: true,
      ),
      AccountSession(
        deviceId: 'OLD',
        name: 'Old phone',
        isCurrent: false,
        verified: false,
      ),
    ];
    await openSettings(tester);
    await tester.tap(find.text('Sessions'));
    await settle(tester);
    expect(find.text('This device'), findsWidgets);

    await tester.tap(find.text('Old phone'));
    await settle(tester);
    await tester.tap(find.text('Sign out').last);
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('password')), 'nope');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
    await settle(tester);
    expect(find.text('That password isn’t right.'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('password')), 'pw');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
    await settle(tester);
    expect(rust.client.signOutAttempts, [
      ('OLD', null),
      ('OLD', 'nope'),
      ('OLD', 'pw'),
    ]);
    expect(find.text('Old phone'), findsNothing, reason: 'reloaded');
  });
}
