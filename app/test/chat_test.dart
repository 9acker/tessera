import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

import 'fake_rust.dart';

late FakeRust rust;

final composer = find.byKey(const ValueKey('composer'));

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void setWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

final family = room(
  'Family',
  id: '!family:example.org',
  lastMessage: 'Dinner at 7?',
  lastSender: 'Bob',
);

/// Logged in, chat list showing [family] (and a DM), nothing opened yet.
Future<void> home(WidgetTester tester) async {
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([
    family,
    room(
      'Carol',
      id: '!carol:example.org',
      direct: true,
      lastMessage: 'ok!',
      lastSender: 'Carol',
    ),
  ]);
  await settle(tester);
}

/// Opens [family] and fills its timeline with [rows].
Future<FakeTimeline> openFamily(
  WidgetTester tester,
  List<TimelineRow> rows,
) async {
  await tester.tap(find.text('Family').first);
  await settle(tester);
  final t = rust.client.timelines['!family:example.org']!;
  t.reset(rows);
  await settle(tester);
  return t;
}

void main() {
  setUp(() => rust = installFakeRust());

  group('layout', () {
    testWidgets('wide windows show the list and the open chat side by side', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      expect(find.text('Pick a chat to start'), findsOneWidget);

      await openFamily(tester, [msg(r'$1', 'hello')]);
      expect(find.text('Chats'), findsOneWidget, reason: 'list stays visible');
      expect(find.text('hello'), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      // Switching chats replaces the right pane.
      await tester.tap(find.text('Carol'));
      await settle(tester);
      expect(
        rust.client.timelines.keys,
        containsAll(['!family:example.org', '!carol:example.org']),
      );
      expect(find.text('hello'), findsNothing);
    });

    testWidgets('phones open a chat as its own screen', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      await openFamily(tester, [msg(r'$1', 'hello')]);
      expect(find.text('Chats'), findsNothing);
      expect(find.byType(BackButton), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text('Chats'), findsOneWidget);
    });

    testWidgets('a chat that failed to open can be tried again', (
      tester,
    ) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      rust.client.failOpens = 1;
      await tester.tap(find.text('Family').first);
      await settle(tester);
      expect(find.textContaining('took too long'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('retry-open')));
      await settle(tester);
      rust.client.timelines['!family:example.org']!.reset([
        msg('m1', 'Hello again'),
      ]);
      await settle(tester);
      expect(find.text('Hello again'), findsOneWidget);
      expect(find.byKey(const ValueKey('retry-open')), findsNothing);
    });

    testWidgets('the chat list previews the last message', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      expect(find.text('Bob: Dinner at 7?'), findsOneWidget);
      expect(find.text('ok!'), findsOneWidget, reason: 'DMs skip the name');
    });
  });

  group('messages', () {
    testWidgets('render text, runs, dividers, quotes, reactions and states', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 900));
      await home(tester);
      await openFamily(tester, [
        dayRow(today(0)),
        msg(r'$1', 'first', ts: today(12, 0)),
        msg(r'$2', 'second', ts: today(12, 1)),
        msg(
          r'$3',
          'mine',
          own: true,
          ts: today(12, 2),
          reactions: [ReactionCount(key: '👍', count: 2, own: true)],
        ),
        msg(
          r'$4',
          'answer',
          ts: today(12, 3),
          reply: const ReplyQuote(
            key: r'$3',
            senderName: 'Alice',
            text: 'mine',
          ),
        ),
        msg(r'$5', '', kind: MessageKind.deleted, ts: today(12, 4)),
        msg(r'$6', '', kind: MessageKind.undecryptable, ts: today(12, 5)),
        msg(
          r'$7',
          'Carol joined',
          kind: MessageKind.roomEvent,
          ts: today(12, 6),
        ),
        msg(
          r'$8',
          'fixed',
          own: true,
          edited: true,
          ts: today(12, 7),
          delivery: DeliveryState.failed,
        ),
      ]);

      expect(find.text('Today'), findsOneWidget);
      // Bob's two messages form one run: his name appears once for it.
      expect(
        find.text('Bob'),
        findsNWidgets(2),
        reason: 'one run for the first two, then again after Alice',
      );
      expect(find.text('👍 2'), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget, reason: 'quote header');
      expect(find.text('Message deleted'), findsOneWidget);
      expect(find.text('Waiting for this message’s key'), findsOneWidget);
      expect(find.text('Carol joined'), findsOneWidget);
      expect(find.textContaining('edited'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });

    testWidgets('live updates add and change messages', (tester) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);

      t.push(
        msg('txn1', 'on its way', own: true, delivery: DeliveryState.sending),
      );
      await settle(tester);
      expect(find.text('on its way'), findsOneWidget);
      expect(find.byIcon(Icons.schedule), findsOneWidget);

      t.replace(1, msg(r'$2', 'on its way', own: true));
      await settle(tester);
      expect(find.byIcon(Icons.schedule), findsNothing);
      expect(find.byIcon(Icons.check), findsOneWidget);
    });

    testWidgets('opening a chat and new messages mark it read', (tester) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);
      expect(t.markReads, 1);
      t.push(msg(r'$2', 'new'));
      await settle(tester);
      expect(t.markReads, 2);
    });

    testWidgets('short chats load older messages to fill the screen', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);
      expect(t.olderLoads, 1);
    });

    testWidgets('quoted messages not loaded yet are fetched once', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [
        msg(r'$1', 'answer', reply: const ReplyQuote(key: r'$old')),
        msg(
          r'$2',
          'other',
          reply: const ReplyQuote(
            key: r'$1',
            senderName: 'Bob',
            text: 'answer',
          ),
        ),
      ]);
      expect(t.replyDetailsLoaded, [r'$1']);
      t.push(msg(r'$3', 'new'));
      await settle(tester);
      expect(t.replyDetailsLoaded, [r'$1'], reason: 'asked only once');
    });

    testWidgets('loading older messages is retried after it failed', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      rust.client.timelines['!family:example.org'] = FakeTimeline()
        ..olderFailures = 2;
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);
      expect(t.olderLoads, 1);
      await tester.pump(const Duration(seconds: 2));
      expect(t.olderLoads, 2, reason: 'first retry after 2 s');
      await tester.pump(const Duration(seconds: 3));
      expect(t.olderLoads, 2, reason: 'then it waits longer');
      await tester.pump(const Duration(seconds: 1));
      expect(t.olderLoads, 3);
      await tester.pump(const Duration(seconds: 60));
      expect(t.olderLoads, 3, reason: 'no more retries once it worked');
    });

    testWidgets('a failed load of older messages says so, with a retry', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      rust.client.timelines['!family:example.org'] = FakeTimeline()
        ..olderFailures = 1;
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);
      expect(find.text('Couldn’t load older messages'), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await settle(tester);
      expect(t.olderLoads, 2);
      expect(find.text('Couldn’t load older messages'), findsNothing);
      await tester.pump(const Duration(seconds: 60));
      expect(t.olderLoads, 2, reason: 'the pending retry was dropped');
    });
  });

  group('jump to a reply\'s original', () {
    /// Lets the jump scroll and load, frame by frame.
    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await settle(tester);
    }

    bool onScreen(WidgetTester tester, String text) {
      final found = find.text(text);
      if (found.evaluate().isEmpty) return false;
      final r = tester.getRect(found);
      return r.top >= 0 && r.bottom <= 800;
    }

    List<TimelineRow> filler(int n, {int from = 0}) => [
      for (var i = from; i < from + n; i++)
        msg('\$f$i', 'filler $i', ts: today(10, i % 60)),
    ];

    final answer = msg(
      r'$answer',
      'my answer',
      ts: today(13),
      reply: const ReplyQuote(
        key: r'$orig',
        senderName: 'Bob',
        text: 'the original',
      ),
    );

    testWidgets('scrolls up to a loaded message and lights it up', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      await openFamily(tester, [
        msg(r'$orig', 'first words', ts: today(9)),
        ...filler(40),
        answer,
      ]);
      expect(onScreen(tester, 'first words'), isFalse);
      await tester.tap(find.byKey(const ValueKey(r'quote-$orig')));
      await frames(tester);
      expect(onScreen(tester, 'first words'), isTrue);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('loads older messages until the original is there', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      rust.client.timelines['!family:example.org'] = FakeTimeline();
      final newer = [...filler(30, from: 100), answer];
      final t = await openFamily(tester, newer);
      var pages = 0;
      t.onLoadOlder = () {
        pages++;
        // Older pages go on top; the original comes with the second one.
        t.reset([
          for (var p = pages; p > 0; p--) ...[
            ...filler(30, from: p * 1000),
            if (p == 2) msg(r'$orig', 'first words', ts: today(8)),
          ],
          ...newer,
        ]);
      };
      await tester.tap(find.byKey(const ValueKey(r'quote-$orig')));
      await frames(tester);
      await frames(tester);
      expect(pages, greaterThanOrEqualTo(2));
      expect(onScreen(tester, 'first words'), isTrue);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('says so when the original is not in the chat', (tester) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      rust.client.timelines['!family:example.org'] = FakeTimeline()
        ..startReached = true;
      await openFamily(tester, [...filler(5), answer]);
      await tester.tap(find.byKey(const ValueKey(r'quote-$orig')));
      await frames(tester);
      expect(find.text('Couldn’t find the original message'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('composer', () {
    testWidgets('Enter sends, Shift+Enter does not', (tester) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);

      await tester.enterText(composer, 'hi **all**');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(tester);
      expect(t.sent, isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(t.sent.single, (body: 'hi **all**', replyTo: null));
      expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
    });

    testWidgets('the send button sends; empty text cannot be sent', (
      tester,
    ) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);
      final send = find.widgetWithIcon(IconButton, Icons.send_rounded);
      expect(tester.widget<IconButton>(send).onPressed, isNull);
      await tester.enterText(composer, '   ');
      await tester.pump();
      expect(tester.widget<IconButton>(send).onPressed, isNull);
      await tester.enterText(composer, 'from my phone');
      await tester.pump();
      await tester.tap(send);
      await settle(tester);
      expect(t.sent.single.body, 'from my phone');
    });

    testWidgets('reply from the message menu', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'question?')]);

      await tester.longPress(find.text('question?'));
      await settle(tester);
      await tester.tap(find.text('Reply'));
      await settle(tester);
      expect(find.text('Replying to Bob'), findsOneWidget);

      await tester.enterText(composer, 'answer');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      expect(t.sent.single, (body: 'answer', replyTo: r'$1'));
      expect(find.text('Replying to Bob'), findsNothing);
    });

    testWidgets('swipe a message to the right to reply', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'question?')]);

      // A short drag springs back without replying.
      await tester.drag(find.text('question?'), const Offset(30, 0));
      await settle(tester);
      expect(find.text('Replying to Bob'), findsNothing);

      await tester.drag(find.text('question?'), const Offset(120, 0));
      await settle(tester);
      expect(find.text('Replying to Bob'), findsOneWidget);

      await tester.enterText(composer, 'answer');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      expect(t.sent.single, (body: 'answer', replyTo: r'$1'));
    });

    testWidgets('cancelling a reply keeps it a plain message', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'question?')]);
      await tester.longPress(find.text('question?'));
      await settle(tester);
      await tester.tap(find.text('Reply'));
      await settle(tester);
      await tester.tap(find.byTooltip('Cancel'));
      await settle(tester);
      await tester.enterText(composer, 'unrelated');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      expect(t.sent.single.replyTo, isNull);
    });

    testWidgets('edit an own message', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'teh plan', own: true)]);

      await tester.longPress(find.text('teh plan'));
      await settle(tester);
      expect(find.text('Delete'), findsOneWidget);
      await tester.tap(find.text('Edit'));
      await settle(tester);
      final field = tester.widget<TextField>(composer);
      expect(field.controller!.text, 'teh plan');

      await tester.enterText(composer, 'the plan');
      await tester.tap(find.byTooltip('Save'));
      await settle(tester);
      expect(t.edits.single, (key: r'$1', body: 'the plan'));
      expect(t.sent, isEmpty);
    });

    testWidgets('a draft stays when leaving the chat, and after an edit', (
      tester,
    ) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      await openFamily(tester, [msg(r'$1', 'teh plan', own: true)]);
      await tester.enterText(composer, 'half a thought');
      await tester.pump();
      await tester.tap(find.byType(BackButton));
      await settle(tester);

      await openFamily(tester, [msg(r'$1', 'teh plan', own: true)]);
      String text() => tester.widget<TextField>(composer).controller!.text;
      expect(text(), 'half a thought');

      // Editing borrows the field; the draft comes back afterwards.
      await tester.longPress(find.text('teh plan'));
      await settle(tester);
      await tester.tap(find.text('Edit'));
      await settle(tester);
      expect(text(), 'teh plan');
      await tester.enterText(composer, 'the plan');
      await tester.tap(find.byTooltip('Save'));
      await settle(tester);
      expect(text(), 'half a thought');

      // Sent, it's gone.
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      await tester.tap(find.text('Family').first);
      await settle(tester);
      expect(text(), isEmpty);
    });

    testWidgets('on phones Select text selects in the bubble', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      await openFamily(tester, [msg(r'$1', 'call me at 555 0123')]);
      await tester.longPress(find.text('call me at 555 0123'));
      await settle(tester);
      expect(find.byType(SelectionArea), findsNothing);
      await tester.tap(find.text('Select text'));
      await settle(tester);
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);

      // All of it is selected, with the system's toolbar to copy it.
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.tap(find.text('Copy'));
      await settle(tester);
      expect(copied, 'call me at 555 0123');
      expect(find.byType(SelectionArea), findsNothing, reason: 'done');

      // A tap elsewhere ends selecting too.
      await tester.longPress(find.text('call me at 555 0123'));
      await settle(tester);
      await tester.tap(find.text('Select text'));
      await settle(tester);
      expect(find.byType(SelectionArea), findsOneWidget);
      await tester.tapAt(const Offset(200, 120));
      await settle(tester);
      expect(find.byType(SelectionArea), findsNothing);
    });

    testWidgets('on desktops text is selected right in the bubble', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      setWindow(tester, const Size(800, 800));
      await home(tester);
      await openFamily(tester, [msg(r'$1', 'call me at 555 0123')]);
      final text = find.text('call me at 555 0123', findRichText: true);
      final box = tester.getRect(text);

      // A mouse drag from the start to the middle selects part of it.
      final drag = await tester.startGesture(
        box.centerLeft + const Offset(1, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 50));
      await drag.moveTo(box.center);
      await tester.pump();
      await drag.up();
      await tester.pump(const Duration(milliseconds: 400));

      // A right click opens the message menu, with the selection to copy.
      await tester.tapAt(
        box.centerLeft + const Offset(4, 0),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await settle(tester);
      expect(find.text('Copy selection'), findsOneWidget);
      expect(find.text('Copy text'), findsOneWidget);
      expect(find.text('Select text'), findsNothing, reason: 'not needed');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets("others' messages cannot be edited or deleted", (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      await openFamily(tester, [msg(r'$1', 'not yours')]);
      await tester.longPress(find.text('not yours'));
      await settle(tester);
      expect(find.text('Reply'), findsOneWidget);
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete'), findsNothing);
    });

    testWidgets('delete asks first', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'regret', own: true)]);
      await tester.longPress(find.text('regret'));
      await settle(tester);
      await tester.tap(find.text('Delete'));
      await settle(tester);
      expect(find.text('Delete message?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await settle(tester);
      expect(t.deleted, [r'$1']);
    });
  });

  group('reactions', () {
    testWidgets('tapping a reaction toggles it', (tester) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [
        msg(
          r'$1',
          'nice',
          reactions: [ReactionCount(key: '🎉', count: 1, own: false)],
        ),
      ]);
      await tester.tap(find.text('🎉'));
      await settle(tester);
      expect(t.reactions.single, (key: r'$1', reaction: '🎉'));
    });

    testWidgets('quick reactions from the menu', (tester) async {
      setWindow(tester, const Size(400, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'nice')]);
      await tester.longPress(find.text('nice'));
      await settle(tester);
      await tester.tap(find.byTooltip('React 😂'));
      await settle(tester);
      expect(t.reactions.single, (key: r'$1', reaction: '😂'));
    });
  });

  testWidgets('on wide screens a snackbar shows once, not under both panes', (
    tester,
  ) async {
    setWindow(tester, const Size(1200, 800));
    await home(tester);
    await openFamily(tester, [msg(r'$1', 'regret', own: true)]);
    // Any snackbar from the chat pane: a failed send restores the text and explains.
    final t = rust.client.timelines['!family:example.org']!;
    t.failSends = true;
    await tester.enterText(composer, 'oops');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await settle(tester);
    expect(find.textContaining('Could not send'), findsOneWidget);
  });

  group('typing and read receipts', () {
    testWidgets('shows who is typing', (tester) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);
      t.typingNames.add(['Bob']);
      await settle(tester);
      expect(find.text('Bob is typing…'), findsOneWidget);
      t.typingNames.add(['Bob', 'Carol']);
      await settle(tester);
      expect(find.text('Bob and Carol are typing…'), findsOneWidget);
      t.typingNames.add(['Bob', 'Carol', 'Dan']);
      await settle(tester);
      expect(find.text('Several people are typing…'), findsOneWidget);
      t.typingNames.add([]);
      await settle(tester);
      expect(find.textContaining('typing'), findsNothing);
    });

    testWidgets('typing is sent while writing and withdrawn on send', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, 'h');
      await tester.enterText(composer, 'hi');
      await tester.pump();
      expect(t.typingSent, [true], reason: 'not again for every key');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(t.typingSent, [true, false]);
    });

    testWidgets('typing stops after a pause', (tester) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      final t = await openFamily(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, 'thinking');
      await tester.pump(const Duration(seconds: 6));
      expect(t.typingSent, [true, false]);
    });

    testWidgets('own messages get a double tick once someone has read them', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      await openFamily(tester, [
        msg(r'$1', 'old', own: true, ts: today(10)),
        msg(
          r'$2',
          'read up to here',
          own: true,
          ts: today(11),
          readBy: const [Reader(userId: '@bob:example.org', name: 'Bob')],
        ),
        msg(r'$3', 'not yet', own: true, ts: today(12)),
      ]);
      expect(
        find.bySemanticsLabel('Read'),
        findsNothing,
      ); // semantics off in tests
      expect(
        find.byIcon(Icons.done_all),
        findsNWidgets(2),
        reason: r'$1 and $2',
      );
      expect(find.byIcon(Icons.check), findsOneWidget, reason: r'$3 only sent');
    });

    testWidgets('a reply from someone else means they read what came before', (
      tester,
    ) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      await openFamily(tester, [
        msg(r'$1', 'question?', own: true, ts: today(10)),
        msg(r'$2', 'answer', ts: today(11)),
      ]);
      expect(find.byIcon(Icons.done_all), findsOneWidget);
    });

    testWidgets('groups show who read up to a message', (tester) async {
      setWindow(tester, const Size(1200, 800));
      await home(tester);
      await openFamily(tester, [
        msg(
          r'$1',
          'hello all',
          own: true,
          readBy: const [
            Reader(userId: '@bob:example.org', name: 'Bob'),
            Reader(userId: '@carol:example.org', name: 'Carol'),
            Reader(userId: '@dan:example.org', name: 'Dan'),
            Reader(userId: '@eve:example.org', name: 'Eve'),
          ],
        ),
      ]);
      expect(find.byTooltip('Read by Bob, Carol, Dan, Eve'), findsOneWidget);
      expect(find.text('+1'), findsOneWidget);
    });
  });
}
