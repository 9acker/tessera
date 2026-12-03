import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/members.dart';
import 'package:tessera/src/rust/api/security.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

/// Phone-sized, logged in, the Family group open with a message from Bob.
Future<void> openFamily(WidgetTester tester) async {
  tester.view.physicalSize = const Size(420, 860);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  rust.client.members = const [
    Member(
      userId: '@alice:example.org',
      displayName: 'Alice',
      role: Role.admin,
      invited: false,
    ),
    Member(
      userId: '@bob:example.org',
      displayName: 'Bob',
      role: Role.member,
      invited: false,
    ),
  ];
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([room('Family', id: '!family:example.org')]);
  await settle(tester);
  await tester.tap(find.text('Family'));
  await settle(tester);
  rust.client.timelines['!family:example.org']!.reset([msg(r'$1', 'hello')]);
  await settle(tester);
}

void main() {
  setUp(() => rust = installFakeRust());

  testWidgets('the chat header opens its info: members, notifications, leave', (
    tester,
  ) async {
    await openFamily(tester);
    await tester.tap(find.byKey(const ValueKey('chat-header')));
    await settle(tester);
    expect(find.text('Dinner plans'), findsOneWidget);
    expect(find.text('2 members'), findsOneWidget);
    expect(find.text('Admin'), findsOneWidget);

    await tester.tap(find.text('Off'));
    await settle(tester);
    expect(rust.client.notificationModes, [NotificationMode.mute]);

    await tester.scrollUntilVisible(find.text('Leave group'), 100);
    await tester.tap(find.text('Leave group'));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Leave'));
    await settle(tester);
    expect(rust.client.left, ['!family:example.org']);
    expect(find.text('Chats'), findsOneWidget, reason: 'back to the list');
  });

  testWidgets('tapping a sender opens their profile; message and remove', (
    tester,
  ) async {
    await openFamily(tester);
    await tester.tap(find.text('Bob').last);
    // The bubble also takes double taps (❤️): a single tap waits that out.
    await settle(tester);
    await settle(tester);
    expect(find.text('@bob:example.org'), findsOneWidget);

    await tester.tap(find.text('Remove from chat'));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await settle(tester);
    expect(rust.client.removed, ['@bob:example.org']);
    expect(find.text('Remove from chat'), findsNothing, reason: 'reloaded');

    await tester.tap(find.text('Message'));
    await settle(tester);
    expect(rust.client.directChats, ['@bob:example.org']);
    rust.client.rooms.add([
      room('Family', id: '!family:example.org'),
      room('Bob', id: '!dm-@bob:example.org', direct: true),
    ]);
    await settle(tester);
    expect(
      rust.client.timelines.keys,
      contains('!dm-@bob:example.org'),
      reason: 'the direct chat opened',
    );
  });

  testWidgets('people are verified from their profile, again after a change', (
    tester,
  ) async {
    rust.client.changedIdentities.add('@bob:example.org');
    await openFamily(tester);
    await tester.tap(find.text('Bob').last);
    await settle(tester);
    await settle(tester);
    expect(find.textContaining('identity has changed'), findsOneWidget);

    await tester.tap(find.text('Verify again'));
    await settle(tester);
    expect(rust.client.withdrawn, ['@bob:example.org']);
    final v = rust.client.lastUserVerification!;
    v.step(VerificationStage.waiting);
    await settle(tester);
    expect(find.text('Waiting for Bob'), findsOneWidget);
    v.step(VerificationStage.compare, emojis: sevenEmoji);
    await settle(tester);
    expect(find.textContaining('Compare with what Bob sees'), findsOneWidget);
    await tester.tap(find.text('They match'));
    await settle(tester);
    expect(v.calls, ['confirm']);

    rust.client.verifiedUsers.add('@bob:example.org');
    v.step(VerificationStage.done);
    await settle(tester);
    await tester.tap(find.text('Done'));
    await settle(tester);
    expect(find.byTooltip('Verified'), findsOneWidget, reason: 'reloaded');
    expect(find.text('Verify'), findsNothing);
    expect(find.textContaining('identity has changed'), findsNothing);
  });
}
