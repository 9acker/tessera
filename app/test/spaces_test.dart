import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/src/rust/api/client.dart';

import 'chat_list_test.dart' show home, settle, shownNames;
import 'chat_list_test.dart' as chat_list;
import 'fake_rust.dart';

final _rooms = [
  room('Lobby', id: '!lobby:x', unread: 2),
  room('Dev', id: '!dev:x', mentions: 1, unread: 1),
  room('Mum', id: '!mum:x', direct: true),
];

final _spaces = [
  space('Club', id: '!club:x', rooms: ['!lobby:x', '!dev:x', '!team:x']),
  space('Team', id: '!team:x', level: 1, rooms: ['!dev:x']),
  space('Empty', id: '!empty:x', rooms: ['!gone:x']),
];

Future<void> withSpaces(
  WidgetTester tester, {
  Size size = const Size(400, 800),
  List<SpaceEntry>? spaces,
  List<ChatListEntry>? rooms,
}) async {
  await home(tester, rooms ?? _rooms, size: size);
  chat_list.rust.client.spaces.add(spaces ?? _spaces);
  await settle(tester);
}

void main() {
  setUp(() => chat_list.rust = installFakeRust());

  testWidgets('without spaces the title is plain', (tester) async {
    await home(tester, _rooms);
    expect(find.byKey(const ValueKey('space-title')), findsNothing);
    expect(shownNames(tester), ['Lobby', 'Dev', 'Mum']);
  });

  group('phone', () {
    testWidgets('the title picks a space, back returns to all', (tester) async {
      await withSpaces(tester);
      expect(shownNames(tester), ['Lobby', 'Dev', 'Mum']);

      await tester.tap(find.byKey(const ValueKey('space-title')));
      await settle(tester);
      // The mention in Dev counts for the space.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('pick-!club:x')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('pick-!club:x')));
      await settle(tester);
      expect(shownNames(tester), ['Lobby', 'Dev']);
      expect(find.text('Club'), findsOneWidget);

      // A sub-space covers only its own chats.
      await tester.tap(find.byKey(const ValueKey('space-title')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('pick-!team:x')));
      await settle(tester);
      expect(shownNames(tester), ['Dev']);

      // Back leaves the space before leaving the app.
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(shownNames(tester), ['Lobby', 'Dev', 'Mum']);
    });

    testWidgets('a space without joined chats says so', (tester) async {
      await withSpaces(tester);
      await tester.tap(find.byKey(const ValueKey('space-title')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('pick-!empty:x')));
      await settle(tester);
      expect(find.text('No chats from this space yet'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('all-chats')));
      await settle(tester);
      expect(shownNames(tester), ['Lobby', 'Dev', 'Mum']);
    });

    testWidgets('an invitation to a space says so', (tester) async {
      await home(tester, [
        room('Club', id: '!club:x', invite: true, space: true),
      ]);
      expect(find.text('Invitation to a space'), findsOneWidget);
    });
  });

  group('desktop', () {
    const wide = Size(1200, 800);

    testWidgets('the bar filters and shows sub-spaces of the chosen one', (
      tester,
    ) async {
      await withSpaces(tester, size: wide);
      expect(find.byKey(const ValueKey('space-title')), findsNothing);
      expect(find.byKey(const ValueKey('space-!team:x')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('space-!club:x')));
      await settle(tester);
      expect(shownNames(tester), ['Lobby', 'Dev']);
      expect(find.byKey(const ValueKey('space-!team:x')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('space-all')));
      await settle(tester);
      expect(shownNames(tester), ['Lobby', 'Dev', 'Mum']);
    });

    testWidgets('the bar can be hidden and shown again', (tester) async {
      await withSpaces(tester, size: wide);
      await tester.tap(find.byKey(const ValueKey('hide-spaces')));
      await settle(tester);
      expect(find.byKey(const ValueKey('space-!club:x')), findsNothing);

      // Hidden, the title picks the space.
      await tester.tap(find.byKey(const ValueKey('space-title')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('pick-!club:x')));
      await settle(tester);
      expect(shownNames(tester), ['Lobby', 'Dev']);

      await tester.tap(find.byKey(const ValueKey('space-title')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('show-spaces')));
      await settle(tester);
      expect(find.byKey(const ValueKey('space-!club:x')), findsOneWidget);
    });
  });
}
