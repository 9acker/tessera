import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/account.dart';
import 'package:tessera/state/files.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/theme.dart';
import 'package:tessera/widgets/accent_picker.dart';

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
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  await tester.tap(find.byKey(const ValueKey('settings')));
  await settle(tester);
}

void main() {
  setUp(() => rust = installFakeRust());

  testWidgets('accent colour and dark mode change the whole app', (
    tester,
  ) async {
    await openSettings(tester);
    Color own(BuildContext c) => TesseraColors.of(c).ownBubble;
    final context = tester.element(find.byType(AppearanceSettings));
    expect(own(context), defaultAccent);

    await tester.ensureVisible(find.byKey(const ValueKey('accent-Copper')));
    await tester.tap(find.byKey(const ValueKey('accent-Copper')));
    await settle(tester);
    expect(session.appearance.accent, const Color(0xFFB5562B));
    expect(
      own(tester.element(find.byType(AppearanceSettings))),
      const Color(0xFFB5562B),
    );

    await tester.tap(find.text('Dark'));
    await settle(tester);
    expect(session.appearance.mode, ThemeMode.dark);
    expect(
      Theme.of(tester.element(find.byType(AppearanceSettings))).brightness,
      Brightness.dark,
    );

    // Any colour: the picker's sliders.
    await tester.ensureVisible(find.byKey(const ValueKey('accent-custom')));
    await tester.tap(find.byKey(const ValueKey('accent-custom')));
    await settle(tester);
    await tester.drag(
      find.descendant(
        of: find.byKey(const ValueKey('accent-hue')),
        matching: find.byType(Slider),
      ),
      const Offset(-60, 0),
    );
    await tester.pump();
    await tester.tap(find.text('Use'));
    await settle(tester);
    final picked = session.appearance.accent;
    expect(picked, isNot(const Color(0xFFB5562B)));
    expect(own(tester.element(find.byType(AppearanceSettings))), picked);
  });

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
