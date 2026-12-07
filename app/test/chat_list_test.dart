import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/state/chat_list_changes.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> home(
  WidgetTester tester,
  List<ChatListEntry> rooms, {
  Size size = const Size(400, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add(rooms);
  await settle(tester);
}

/// Names of the chats shown, top to bottom.
List<String> shownNames(WidgetTester tester) => tester
    .widgetList<ListTile>(find.byType(ListTile))
    .map((t) => (t.title! as Text).data!)
    .toList();

void main() {
  setUp(() => rust = installFakeRust());

  group('grouping', () {
    testWidgets('pinned chats come first, low priority ones get one row', (
      tester,
    ) async {
      await home(tester, [
        room('Newest', id: '!new:x'),
        room('Big group', id: '!big:x', unread: 120, lowPriority: true),
        room('Pinned', id: '!pin:x', favourite: true),
        room('Quiet', id: '!quiet:x', lowPriority: true),
      ]);
      expect(shownNames(tester), ['Low priority', 'Pinned', 'Newest']);
      expect(find.byKey(const ValueKey('pinned')), findsOneWidget);
      // Names of the low-priority chats with news, but no count.
      expect(find.text('Big group'), findsOneWidget);
      expect(find.text('120'), findsNothing);
      expect(find.text('99+'), findsNothing);

      // They unfold below their row, above the main list.
      await tester.tap(find.byKey(const ValueKey('low-priority')));
      await settle(tester);
      expect(shownNames(tester), [
        'Low priority',
        'Big group',
        'Quiet',
        'Pinned',
        'Newest',
      ]);
      expect(find.text('99+'), findsOneWidget, reason: 'counted, but greyed');

      // Back folds them again, not leaving the app.
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(shownNames(tester), ['Low priority', 'Pinned', 'Newest']);

      // So does a tap on the row, and the mouse's back button.
      await tester.tap(find.byKey(const ValueKey('low-priority')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('low-priority')));
      await settle(tester);
      expect(shownNames(tester), ['Low priority', 'Pinned', 'Newest']);
      await tester.tap(find.byKey(const ValueKey('low-priority')));
      await settle(tester);
      final mouse = await tester.startGesture(
        tester.getCenter(find.text('Newest')),
        kind: PointerDeviceKind.mouse,
        buttons: kBackMouseButton,
      );
      await mouse.up();
      await settle(tester);
      expect(shownNames(tester), ['Low priority', 'Pinned', 'Newest']);
    });

    testWidgets('search finds low-priority chats too', (tester) async {
      await home(tester, [
        room('Rust talk', id: '!rust:x', lowPriority: true),
        room('Family', id: '!family:x'),
      ]);
      await tester.enterText(find.byKey(const ValueKey('chat-search')), 'rust');
      await settle(tester);
      expect(shownNames(tester), ['Rust talk']);
    });

    testWidgets('a mention in a low-priority chat still shows', (tester) async {
      await home(tester, [
        room('Big group', unread: 40, mentions: 2, lowPriority: true),
        room('Family'),
      ]);
      final row = find.byKey(const ValueKey('low-priority'));
      expect(
        find.descendant(of: row, matching: find.text('2')),
        findsOneWidget,
      );
    });
  });

  group('actions', () {
    Future<void> longPress(WidgetTester tester, String name) async {
      await tester.longPress(find.text(name));
      await settle(tester);
    }

    testWidgets('mark as read clears the badge at once', (tester) async {
      await home(tester, [room('Family', id: '!family:x', unread: 3)]);
      expect(find.text('3'), findsOneWidget);
      await longPress(tester, 'Family');
      await tester.tap(find.text('Mark as read'));
      await settle(tester);
      expect(rust.client.roomActions, [('read', '!family:x', null)]);
      expect(find.byKey(const ValueKey('unread-badge')), findsNothing);
    });

    testWidgets('mark as unread shows a dot', (tester) async {
      await home(tester, [room('Family', id: '!family:x')]);
      await longPress(tester, 'Family');
      await tester.tap(find.text('Mark as unread'));
      await settle(tester);
      expect(rust.client.roomActions, [('unread', '!family:x', null)]);
      expect(find.byKey(const ValueKey('unread-badge')), findsOneWidget);
    });

    testWidgets('pinning moves a chat to the top', (tester) async {
      await home(tester, [
        room('Newest', id: '!new:x'),
        room('Old friend', id: '!old:x'),
      ]);
      await longPress(tester, 'Old friend');
      await tester.tap(find.text('Pin to top'));
      await settle(tester);
      expect(rust.client.roomActions, [('favourite', '!old:x', true)]);
      expect(shownNames(tester), ['Old friend', 'Newest']);

      // The server confirms; the list stays the same.
      rust.client.rooms.add([
        room('Newest', id: '!new:x'),
        room('Old friend', id: '!old:x', favourite: true),
      ]);
      await settle(tester);
      expect(shownNames(tester), ['Old friend', 'Newest']);
    });

    testWidgets('moving to low priority can be undone', (tester) async {
      await home(tester, [
        room('Big group', id: '!big:x', unread: 7),
        room('Family', id: '!family:x'),
      ]);
      await longPress(tester, 'Big group');
      await tester.tap(find.text('Move to Low priority'));
      await settle(tester);
      expect(shownNames(tester), ['Low priority', 'Family']);

      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(rust.client.roomActions, [
        ('lowPriority', '!big:x', true),
        ('lowPriority', '!big:x', false),
      ]);
      expect(shownNames(tester), ['Big group', 'Family']);
    });

    testWidgets('mark all as read in Low priority', (tester) async {
      await home(tester, [
        room('A', id: '!a:x', unread: 5, lowPriority: true),
        room('B', id: '!b:x', lowPriority: true),
        room('C', id: '!c:x', unread: 1, lowPriority: true),
      ]);
      await tester.tap(find.byKey(const ValueKey('low-priority')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('mark-all-read')));
      await settle(tester);
      expect(rust.client.roomActions, [
        ('read', '!a:x', null),
        ('read', '!c:x', null),
      ]);
      expect(find.byKey(const ValueKey('unread-badge')), findsNothing);
    });

    testWidgets('a failed action is undone and explained', (tester) async {
      await home(tester, [room('Family', id: '!family:x', unread: 3)]);
      rust.client.failRoomActions = true;
      await longPress(tester, 'Family');
      await tester.tap(find.text('Mark as read'));
      await settle(tester);
      expect(find.text('3'), findsOneWidget);
      expect(find.textContaining('Could not change “Family”'), findsOneWidget);
    });

    testWidgets('right click opens the menu on desktop', (tester) async {
      await home(tester, [
        room('Family', id: '!family:x'),
      ], size: const Size(1200, 800));
      await tester.tap(find.text('Family'), buttons: kSecondaryButton);
      await settle(tester);
      expect(find.text('Pin to top'), findsOneWidget);
      await tester.tap(find.text('Pin to top'));
      await settle(tester);
      expect(rust.client.roomActions, [('favourite', '!family:x', true)]);
    });
  });

  group('ChatListChanges', () {
    test('drops a change once the server agrees, or when it is old', () {
      var now = DateTime(2026);
      final changes = ChatListChanges(now: () => now);
      changes.markRead('!a:x');
      final before = room('A', id: '!a:x', unread: 3);
      expect(changes.apply([before]).single.unreadMessages, 0);
      expect(changes.isEmpty, isFalse);

      expect(changes.apply([room('A', id: '!a:x')]).single.unreadMessages, 0);
      expect(changes.isEmpty, isTrue);

      changes.markRead('!a:x');
      now = now.add(ChatListChanges.maxAge + const Duration(seconds: 1));
      expect(changes.apply([before]).single.unreadMessages, 3);
    });

    test('pinning and low priority exclude each other', () {
      final changes = ChatListChanges();
      changes.setFavourite('!a:x', true);
      final r = changes.apply([room('A', id: '!a:x', lowPriority: true)]);
      expect(r.single.isFavourite, isTrue);
      expect(r.single.isLowPriority, isFalse);
    });
  });
}
