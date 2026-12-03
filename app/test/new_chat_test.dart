import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/src/rust/api/directory.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

const alice = Person(userId: '@alice:example.org', displayName: 'Alice');
const bobP = Person(userId: '@bob:example.org', displayName: 'Bob');

late List<ChatListEntry> listed;

Future<void> home(
  WidgetTester tester, {
  Size size = const Size(1200, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  rust.client.people = [alice, bobP];
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  listed = [room('Family', id: '!family:example.org')];
  rust.client.rooms.add(listed);
  await settle(tester);
}

/// The next sync: the new room shows up in the list.
Future<void> appears(WidgetTester tester, ChatListEntry r) async {
  listed = [r, ...listed.where((x) => x.id != r.id)];
  rust.client.rooms.add(listed);
  await settle(tester);
}

void main() {
  setUp(() => rust = installFakeRust());

  testWidgets('start a direct chat from a search; it opens once it is listed', (
    tester,
  ) async {
    await home(tester);
    await tester.tap(find.byTooltip('New chat'));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('people-search')), 'ali');
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsNothing);

    await tester.tap(find.text('Alice'));
    await settle(tester);
    expect(rust.client.directChats, ['@alice:example.org']);
    expect(
      find.text('New chat'),
      findsNothing,
      reason: 'back on the chat list',
    );

    await appears(
      tester,
      room('Alice', id: '!dm-@alice:example.org', direct: true),
    );
    expect(
      rust.client.timelines.keys,
      contains('!dm-@alice:example.org'),
      reason: 'opened in the right pane',
    );
  });

  testWidgets('create a group with people; encryption on by default', (
    tester,
  ) async {
    await home(tester);
    await tester.tap(find.byTooltip('New chat'));
    await settle(tester);
    await tester.tap(find.text('New group'));
    await settle(tester);
    final create = find.widgetWithText(FilledButton, 'Create');
    expect(
      tester.widget<FilledButton>(create).onPressed,
      isNull,
      reason: 'needs a name',
    );

    await tester.enterText(
      find.widgetWithText(TextField, 'Group name'),
      'Climbing',
    );
    await tester.enterText(find.byKey(const ValueKey('people-search')), 'bob');
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    await tester.tap(find.text('Bob').last);
    await settle(tester);
    expect(find.widgetWithText(InputChip, 'Bob'), findsOneWidget);

    await tester.tap(create);
    await settle(tester);
    final g = rust.client.groups.single;
    expect((g.name, g.topic, g.encrypted), ('Climbing', null, true));
    expect(g.people, ['@bob:example.org']);
    await appears(tester, room('Climbing', id: '!group:example.org'));
    expect(rust.client.timelines.keys, contains('!group:example.org'));
  });

  testWidgets('join a room by address, with errors explained', (tester) async {
    await home(tester);
    await tester.tap(find.byTooltip('New chat'));
    await settle(tester);
    await tester.tap(find.text('Join a room'));
    await settle(tester);

    rust.client.joinError = 'could not join the room';
    await tester.enterText(
      find.widgetWithText(TextField, 'Room address or link'),
      '#nope:example.org',
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Join'));
    await settle(tester);
    expect(find.text('could not join the room'), findsOneWidget);

    rust.client.joinError = null;
    await tester.enterText(
      find.widgetWithText(TextField, 'Room address or link'),
      '#tessera:example.org',
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Join'));
    await settle(tester);
    expect(rust.client.joins.last, '#tessera:example.org');
    await appears(tester, room('Tessera', id: '!joined:example.org'));
    expect(rust.client.timelines.keys, contains('!joined:example.org'));
  });

  group('invitations', () {
    testWidgets('show who invited; accepting turns it into the chat', (
      tester,
    ) async {
      await home(tester);
      await appears(
        tester,
        room('Party', id: '!party:example.org', invite: true),
      );
      await tester.tap(find.text('Party'));
      await settle(tester);
      expect(find.text('Bob invited you.'), findsOneWidget);
      expect(
        rust.client.timelines,
        isEmpty,
        reason: 'no timeline for an invitation',
      );

      await tester.tap(find.text('Accept'));
      await settle(tester);
      expect(rust.client.accepted, ['!party:example.org']);
      await appears(tester, room('Party', id: '!party:example.org'));
      expect(rust.client.timelines.keys, contains('!party:example.org'));
      expect(find.text('Bob invited you.'), findsNothing);
    });

    testWidgets('declining closes it', (tester) async {
      await home(tester);
      await appears(
        tester,
        room('Spam', id: '!spam:example.org', invite: true),
      );
      await tester.tap(find.text('Spam'));
      await settle(tester);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(rust.client.declined, ['!spam:example.org']);
      expect(find.text('Pick a chat to start'), findsOneWidget);
    });

    testWidgets('on phones, accepting opens the chat when it has joined', (
      tester,
    ) async {
      await home(tester, size: const Size(400, 800));
      await appears(
        tester,
        room('Party', id: '!party:example.org', invite: true),
      );
      await tester.tap(find.text('Party'));
      await settle(tester);
      await tester.tap(find.text('Accept'));
      await settle(tester);
      await appears(tester, room('Party', id: '!party:example.org'));
      await settle(tester); // opened in the frame after the list update
      expect(
        find.byType(BackButton),
        findsOneWidget,
        reason: 'the chat screen',
      );
      expect(rust.client.timelines.keys, contains('!party:example.org'));
    });
  });
}
