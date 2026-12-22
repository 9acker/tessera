import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tessera/app.dart';
import 'package:tessera/screens/profile_screen.dart';
import 'package:tessera/src/rust/api/members.dart';
import 'package:tessera/src/rust/api/timeline.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';
import 'package:tessera/widgets/animated_frames.dart';
import 'package:tessera/widgets/composer.dart';
import 'package:tessera/widgets/mxc_image.dart';
import 'package:tessera/widgets/emoji_picker.dart';
import 'package:tessera/widgets/rich_message.dart';

import 'fake_rust.dart';

late FakeRust rust;

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 30)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

final catPack = ImagePack(
  name: 'Cats',
  roomId: '!f:example.org',
  stateKey: 'cats',
  legacy: false,
  everywhere: false,
  items: [
    packItem('wave'),
    packItem('wavy_cat'),
    packItem('catjam'),
    packItem('parrot', emoticon: false, sticker: true),
  ],
);

/// Opens a chat whose timeline shows [rows]; the room offers [packs].
Future<FakeTimeline> chat(
  WidgetTester tester,
  List<TimelineRow> rows, {
  List<ImagePack>? packs,
}) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  rust.client.packs = packs ?? [catPack];
  rust.onRestore = () async => rust.client;
  final session = SessionController(dataDir: () async => '/tmp/tessera-test');
  await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
  await session.restore();
  await settle(tester);
  rust.client.rooms.add([room('Family', id: '!f:example.org')]);
  await settle(tester);
  await tester.tap(find.text('Family'));
  await settle(tester);
  final t = rust.client.timelines['!f:example.org']!;
  t.reset(rows);
  await settle(tester);
  return t;
}

/// The TextSpan showing [text] inside any RichText.
TextSpan spanWith(WidgetTester tester, String text) {
  for (final rt in tester.widgetList<RichText>(find.byType(RichText))) {
    TextSpan? found;
    rt.text.visitChildren((s) {
      if (s is TextSpan && s.text == text) {
        found = s;
        return false;
      }
      return true;
    });
    if (found != null) return found!;
  }
  throw StateError('no span "$text"');
}

TextEditingController field(WidgetTester tester) =>
    tester.widget<TextField>(composer).controller!;

final composer = find.byKey(const ValueKey('composer'));

void main() {
  setUp(() => rust = installFakeRust());

  group('formatted messages', () {
    testWidgets('styles, links, mentions and code', (tester) async {
      final opened = <String>[];
      linkOpener = (url) async => opened.add(url);
      addTearDown(() => linkOpener = openExternalLink);
      await chat(tester, [
        msg(
          r'$1',
          'x',
          rich: [
            paragraph([
              span('hey '),
              span('Alice', mention: '@alice:example.org'),
              span(', look: '),
              span('bold', bold: true),
              span(' '),
              span('code', code: true),
              span(' '),
              span('example.org', link: 'https://example.org'),
            ]),
            paragraph([span('quoted')], quoteDepth: 1),
            paragraph([span('first')], kind: RichBlockKind.listItem, number: 1),
          ],
        ),
      ]);
      expect(spanWith(tester, 'bold').style!.fontWeight, FontWeight.w700);
      expect(spanWith(tester, 'code').style!.fontFamily, 'monospace');
      expect(
        spanWith(tester, 'Alice').style!.backgroundColor,
        isNotNull,
        reason: 'mention pill',
      );
      expect(find.text('1.'), findsOneWidget);
      // Tap the link span itself.
      final link = spanWith(tester, 'example.org');
      (link.recognizer! as TapGestureRecognizer).onTap!();
      expect(opened, ['https://example.org']);
    });

    testWidgets('on desktops a click on a mention opens the profile', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await chat(tester, [
        msg(
          r'$1',
          '@alice:example.org',
          rich: [
            paragraph([
              span('@alice:example.org', mention: '@alice:example.org'),
            ]),
          ],
        ),
      ]);
      await tester.tap(
        find.text('@alice:example.org', findRichText: true),
        kind: PointerDeviceKind.mouse,
      );
      // The bubble waits whether a double tap (a ❤️) follows.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byType(ProfileScreen), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('spoilers stay hidden until tapped', (tester) async {
      await chat(tester, [
        msg(
          r'$1',
          'x',
          rich: [
            paragraph([span('ending: '), span('they win', spoiler: true)]),
          ],
        ),
      ]);
      expect(spanWith(tester, 'they win').style!.color, Colors.transparent);
      (spanWith(tester, 'they win').recognizer! as TapGestureRecognizer)
          .onTap!();
      await tester.pump();
      expect(
        spanWith(tester, 'they win').style!.color,
        isNot(Colors.transparent),
      );
    });

    testWidgets('custom emoji render inline and animated', (tester) async {
      await chat(tester, [
        msg(
          r'$1',
          'hi :wave:',
          rich: [
            paragraph([
              span('hi '),
              span(
                '',
                emoteUrl: 'mxc://example.org/wave',
                emoteShortcode: ':wave:',
              ),
            ]),
          ],
        ),
      ]);
      final req = rust.client.mediaRequests.lastWhere(
        (r) => r.handle == 'mxc://example.org/wave',
      );
      expect(req.animated, isTrue);
      expect(find.byTooltip(':wave:'), findsOneWidget);
    });

    testWidgets('emoji-only messages are big and have no bubble', (
      tester,
    ) async {
      await chat(tester, [msg(r'$1', '🎉', jumbo: true)]);
      expect(spanWith(tester, '🎉').style!.fontSize, 42);
      // No bubble: the message isn't drawn on a coloured container.
      final bubble = find.ancestor(
        of: find.text('🎉', findRichText: true),
        matching: find.byType(Container),
      );
      expect(
        tester.widgetList<Container>(bubble).where((c) => c.decoration != null),
        isEmpty,
      );
    });
  });

  group('picker', () {
    testWidgets('inserting custom emoji and sending stickers', (tester) async {
      final t = await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, 'hi');
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Custom'));
      await settle(tester);
      expect(find.text('Cats'), findsOneWidget);
      expect(
        find.byTooltip(':parrot:'),
        findsNothing,
        reason: 'stickers live in their own tab',
      );

      await tester.tap(find.byTooltip(':wave:'));
      await tester.pump();
      expect(field(tester).text, 'hi :wave: ');

      await tester.tap(find.text('Stickers'));
      await settle(tester);
      await tester.tap(find.byTooltip(':parrot:'));
      await settle(tester);
      expect(t.stickersSent.single.shortcode, 'parrot');
      expect(
        find.text('Cats'),
        findsNothing,
        reason: 'the picker closes after a sticker',
      );
    });

    testWidgets('search filters by shortcode', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Custom'));
      await settle(tester);
      await searchPicker(tester, 'cat');
      await settle(tester);
      expect(find.byTooltip(':wavy_cat:'), findsOneWidget);
      expect(find.byTooltip(':catjam:'), findsOneWidget);
      expect(find.byTooltip(':wave:'), findsNothing);
    });

    testWidgets('explains where packs come from when there are none', (
      tester,
    ) async {
      await chat(tester, [msg(r'$1', 'hello')], packs: []);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Custom'));
      await settle(tester);
      expect(find.textContaining('No custom emoji yet'), findsOneWidget);
    });
  });

  group('mention completion', () {
    void members(Role ownRole) => rust.client.members = [
      Member(
        userId: '@alice:example.org',
        displayName: 'Alice',
        role: ownRole,
        invited: false,
      ),
      const Member(
        userId: '@bob:example.org',
        displayName: 'Bob Lee',
        role: Role.member,
        invited: false,
      ),
      const Member(
        userId: '@kim1:example.org',
        displayName: 'Kim',
        role: Role.member,
        invited: false,
      ),
      const Member(
        userId: '@kim2:other.org',
        displayName: 'Kim',
        role: Role.member,
        invited: false,
      ),
    ];

    testWidgets('@ suggests members and inserts their name', (tester) async {
      members(Role.member);
      final t = await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, 'hi @b');
      await settle(tester);
      expect(find.text('Bob Lee'), findsOneWidget);
      expect(find.text('Alice'), findsNothing, reason: 'not the user');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(field(tester).text, 'hi @Bob Lee ');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(t.sent.single.body, 'hi @Bob Lee');
    });

    testWidgets('a name two members share is inserted as the user ID', (
      tester,
    ) async {
      members(Role.member);
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, '@ki');
      await settle(tester);
      expect(find.text('Kim'), findsNWidgets(2));
      await tester.tap(find.text('Kim').last);
      await settle(tester);
      expect(field(tester).text, '@kim2:other.org ');
    });

    testWidgets('@room is offered to moderators only', (tester) async {
      members(Role.member);
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, '@ro');
      await settle(tester);
      expect(find.text('@room · everyone'), findsNothing);
    });

    testWidgets('@room for moderators', (tester) async {
      members(Role.moderator);
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, '@ro');
      await settle(tester);
      await tester.tap(find.text('@room · everyone'));
      await settle(tester);
      expect(field(tester).text, '@room ');
    });

    test('editing gives mentions their @ back', () {
      final m = msg(
        r'$1',
        'hi Bob Lee and Bob Lee',
        rich: [
          paragraph([
            span('hi '),
            span('Bob Lee', mention: '@bob:example.org'),
            span(' and Bob Lee'),
          ]),
        ],
      );
      expect(editableText(m.message!), 'hi @Bob Lee and Bob Lee');
    });
  });

  group('shortcode completion', () {
    testWidgets('Enter completes instead of sending; then Enter sends', (
      tester,
    ) async {
      final t = await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, 'hi :wav');
      await settle(tester);
      expect(find.text(':wave:'), findsOneWidget);
      expect(find.text(':wavy_cat:'), findsOneWidget);
      expect(find.text(':catjam:'), findsNothing);
      expect(find.text(':wave:').evaluate().length, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(field(tester).text, 'hi :wave: ');
      expect(t.sent, isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(
        t.sent.single.body,
        'hi :wave:',
        reason: 'sending trims the trailing space',
      );
    });

    testWidgets('tapping a suggestion picks it; Escape hides them', (
      tester,
    ) async {
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, ':cat');
      await settle(tester);
      await tester.tap(find.text(':wavy_cat:'));
      await settle(tester);
      expect(field(tester).text, ':wavy_cat: ');

      await tester.enterText(composer, 'x :ca');
      await settle(tester);
      expect(find.text(':catjam:'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.text(':catjam:'), findsNothing);
    });

    testWidgets('one letter or a time does not trigger suggestions', (
      tester,
    ) async {
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, 'at 10:wa');
      await settle(tester);
      expect(
        find.text(':wave:'),
        findsNothing,
        reason: 'needs a space before the colon',
      );
      await tester.enterText(composer, ':w');
      await settle(tester);
      expect(find.text(':wave:'), findsNothing);
    });
  });

  group('standard emoji', () {
    testWidgets(
      'the Emoji tab lists them by category and inserts the character',
      (tester) async {
        await chat(tester, [msg(r'$1', 'hello')]);
        await tester.enterText(composer, 'nice');
        await tester.tap(find.byTooltip('Emoji and stickers'));
        await settle(tester);
        await tester.tap(find.text('Emoji'));
        await settle(tester);
        expect(find.text('Smileys & emotion'), findsOneWidget);
        expect(
          find.text('Animals & nature'),
          findsNothing,
          reason: 'one category at a time, like sticker packs',
        );
        await tester.tap(find.byTooltip('People & body'));
        await settle(tester);
        expect(find.text('People & body'), findsOneWidget);
        expect(find.text('Smileys & emotion'), findsNothing);
        await tester.tap(find.text('👍'));
        await tester.pump();
        expect(field(tester).text, 'nice👍');
      },
    );

    testWidgets('recently used emoji, standard and custom, get a section', (
      tester,
    ) async {
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Emoji'));
      await settle(tester);
      expect(
        find.byTooltip('Recently used'),
        findsNothing,
        reason: 'nothing used yet',
      );
      await tester.tap(find.byTooltip('People & body'));
      await settle(tester);
      await tester.tap(find.text('👍'));
      await tester.tap(find.text('Custom'));
      await settle(tester);
      await tester.tap(find.byTooltip(':catjam:'));
      await tester.tap(find.text('Emoji'));
      await settle(tester);
      expect(
        find.text('Recently used'),
        findsNothing,
        reason: 'the picker stays as it was while open',
      );

      // Closing and reopening shows them, most recent first.
      await tester.tap(find.byTooltip('Close emoji'));
      await settle(tester);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.byTooltip('Recently used'));
      await settle(tester);
      expect(find.text('Recently used'), findsOneWidget);
      expect(find.text('People & body'), findsNothing);
      final picker = find.byType(EmojiPicker);
      final cat = find.descendant(
        of: picker,
        matching: find.byTooltip(':catjam:'),
      );
      final thumbs = find.descendant(of: picker, matching: find.text('👍'));
      expect(tester.getTopLeft(cat).dx, lessThan(tester.getTopLeft(thumbs).dx));
      await tester.tap(thumbs);
      await tester.pump();
      expect(field(tester).text, '👍 :catjam: 👍');
    });

    testWidgets('search finds them by name and shortcode', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Emoji'));
      await settle(tester);
      await searchPicker(tester, 'thumbs');
      await settle(tester);
      expect(find.text('👍'), findsOneWidget);
      expect(find.text('😄'), findsNothing);
    });

    testWidgets(':smi completes to the character; custom emoji come first', (
      tester,
    ) async {
      final t = await chat(
        tester,
        [msg(r'$1', 'hello')],
        packs: [
          ImagePack(
            name: 'Mine',
            legacy: false,
            everywhere: false,
            items: [packItem('smirk_cat')],
          ),
        ],
      );
      await tester.enterText(composer, 'hi :smi');
      await settle(tester);
      final chips = tester
          .widgetList<Text>(find.textContaining(RegExp(r'^:smi')))
          .map((t) => t.data)
          .toList();
      expect(chips, [':smirk_cat:', ':smile:']);

      await tester.tap(find.text(':smile:'));
      await settle(tester);
      expect(field(tester).text, 'hi 😄 ');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(t.sent.single.body, 'hi 😄');
    });

    testWidgets(':+1 works', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.enterText(composer, ':+1');
      await settle(tester);
      expect(find.text(':+1:'), findsOneWidget);
    });

    testWidgets('the picker reopens on the tab used last', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')]);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Stickers'));
      await settle(tester);
      await tester.tap(find.byTooltip('Close emoji'));
      await settle(tester);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      expect(
        find.byTooltip(':parrot:'),
        findsOneWidget,
        reason: 'opened on Stickers again',
      );
    });
  });

  group('packs in all chats', () {
    Future<void> openStickers(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Stickers'));
      await settle(tester);
    }

    testWidgets('a room pack can be offered in every chat', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')]);
      await openStickers(tester);
      await tester.tap(find.text('Use in all chats'));
      await settle(tester);
      expect(rust.client.everywhereCalls.single, (
        roomId: '!f:example.org',
        stateKey: 'cats',
        legacy: false,
        enabled: true,
      ));
      expect(
        find.text('In all chats'),
        findsOneWidget,
        reason: 'shown at once, before the next sync',
      );
      expect(
        find.text('Cats is now available in all your chats.'),
        findsOneWidget,
      );

      await tester.tap(find.text('In all chats'));
      await settle(tester);
      expect(rust.client.everywhereCalls.last.enabled, isFalse);
      expect(find.text('Use in all chats'), findsOneWidget);
    });

    testWidgets('a failed change is undone and explained', (tester) async {
      rust.client.failEverywhere = true;
      await chat(tester, [msg(r'$1', 'hello')]);
      await openStickers(tester);
      await tester.tap(find.text('Use in all chats'));
      await settle(tester);
      expect(find.text('Use in all chats'), findsOneWidget);
      expect(find.textContaining('Could not change Cats'), findsOneWidget);
    });

    testWidgets('the personal pack has no toggle (it is everywhere already)', (
      tester,
    ) async {
      await chat(
        tester,
        [msg(r'$1', 'hello')],
        packs: [
          ImagePack(
            name: 'Personal',
            legacy: true,
            everywhere: true,
            items: [packItem('me')],
          ),
        ],
      );
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Custom'));
      await settle(tester);
      expect(find.text('Personal'), findsOneWidget);
      expect(find.text('Use in all chats'), findsNothing);
      expect(find.text('In all chats'), findsNothing);
    });
  });

  testWidgets('picker stickers show a still preview first, then animate', (
    tester,
  ) async {
    await chat(tester, [msg(r'$1', 'hello')]);
    await tester.tap(find.byTooltip('Emoji and stickers'));
    await settle(tester);
    await tester.tap(find.text('Stickers'));
    await settle(tester);
    final parrot = rust.client.mediaRequests
        .where((r) => r.handle == 'mxc://example.org/parrot')
        .toList();
    expect(parrot.map((r) => r.animated), [
      false,
      true,
    ], reason: 'still preview first, then the animation');
    expect(parrot.every((r) => r.maxSize! <= 128), isTrue);
  });

  testWidgets('opening the picker reloads packs, so new ones show up', (
    tester,
  ) async {
    final t = await chat(tester, [msg(r'$1', 'hello')], packs: []);
    t.packList = [catPack];
    await tester.tap(find.byTooltip('Emoji and stickers'));
    await settle(tester);
    expect(t.packRefreshes, 1);
    await tester.tap(find.text('Stickers'));
    await settle(tester);
    expect(find.byTooltip(':parrot:'), findsOneWidget);
  });

  testWidgets('a pack added while the picker is open shows up', (tester) async {
    final t = await chat(tester, [msg(r'$1', 'hello')], packs: []);
    await tester.tap(find.byTooltip('Emoji and stickers'));
    await settle(tester);
    await tester.tap(find.text('Stickers'));
    await settle(tester);
    expect(find.byTooltip(':parrot:'), findsNothing);
    t.packChanges.add([catPack]);
    await settle(tester);
    expect(find.byTooltip(':parrot:'), findsOneWidget);
  });

  testWidgets('closing the chat ends the pack watch', (tester) async {
    final t = await chat(tester, [msg(r'$1', 'hello')]);
    expect(t.closed, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(t.closed, isTrue);
  });

  group('sticker packs as tabs', () {
    final dogs = ImagePack(
      name: 'Dogs',
      roomId: '!f:example.org',
      stateKey: 'dogs',
      legacy: false,
      everywhere: false,
      avatarUrl: 'mxc://example.org/dog-avatar',
      items: [
        packItem('corgi', emoticon: false, sticker: true),
        packItem('pug', emoticon: false, sticker: true),
      ],
    );

    Future<void> openStickers(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Stickers'));
      await settle(tester);
    }

    testWidgets('one tab per pack, showing only that pack', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')], packs: [catPack, dogs]);
      await openStickers(tester);
      expect(find.byTooltip('Cats'), findsOneWidget);
      expect(find.byTooltip('Dogs'), findsOneWidget);
      expect(
        find.byTooltip(':parrot:'),
        findsOneWidget,
        reason: 'first pack shown',
      );
      expect(find.byTooltip(':corgi:'), findsNothing);
      // The tab preview is the pack avatar, as a still image.
      final avatar = rust.client.mediaRequests.lastWhere(
        (r) => r.handle == 'mxc://example.org/dog-avatar',
      );
      expect(avatar.animated, isFalse);

      await tester.tap(find.byTooltip('Dogs'));
      await settle(tester);
      expect(find.byTooltip(':corgi:'), findsOneWidget);
      expect(find.byTooltip(':parrot:'), findsNothing);
      expect(
        find.text('Dogs'),
        findsOneWidget,
        reason: 'pack heading with its name',
      );
    });

    testWidgets('search looks through all packs', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')], packs: [catPack, dogs]);
      await openStickers(tester);
      await searchPicker(tester, 'p');
      await settle(tester);
      expect(find.byTooltip(':parrot:'), findsOneWidget);
      expect(find.byTooltip(':pug:'), findsOneWidget);
      expect(
        find.byTooltip('Dogs'),
        findsNothing,
        reason: 'no tabs while searching',
      );
    });

    testWidgets('the chosen pack is remembered', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')], packs: [catPack, dogs]);
      await openStickers(tester);
      await tester.tap(find.byTooltip('Dogs'));
      await settle(tester);
      await tester.tap(find.byTooltip('Close emoji'));
      await settle(tester);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      expect(find.byTooltip(':corgi:'), findsOneWidget);
    });

    testWidgets('a single pack needs no tabs', (tester) async {
      await chat(tester, [msg(r'$1', 'hello')], packs: [catPack]);
      await openStickers(tester);
      expect(find.byTooltip('Cats'), findsNothing);
      expect(find.byTooltip(':parrot:'), findsOneWidget);
    });
  });

  testWidgets(
    'JPEG thumbnails are not used for stickers (they lose transparency)',
    (tester) async {
      rust.client.jpegThumbnails = true;
      final noAvatar = ImagePack(
        name: 'Birds',
        legacy: false,
        everywhere: false,
        items: [packItem('owl', emoticon: false, sticker: true)],
      );
      await chat(tester, [msg(r'$1', 'hello')], packs: [catPack, noAvatar]);
      await tester.tap(find.byTooltip('Emoji and stickers'));
      await settle(tester);
      await tester.tap(find.text('Stickers'));
      await settle(tester);
      // The bar's preview for a pack without avatar: the original's first frame.
      expect(
        rust.client.mediaRequests.where(
          (r) => r.handle == 'mxc://example.org/owl' && r.maxSize == null,
        ),
        isNotEmpty,
        reason: 'falls back to the original file',
      );
      final owl = find.byWidgetPredicate(
        (w) => w is MxcImage && w.semanticLabel == 'Birds',
      );
      expect(
        find.descendant(of: owl, matching: find.byType(AnimatedFrames)),
        findsOneWidget,
      );
    },
  );

  testWidgets('recently used packs move to the front (on the next opening)', (
    tester,
  ) async {
    final dogs = ImagePack(
      name: 'Dogs',
      roomId: '!f:example.org',
      stateKey: 'dogs-recent',
      legacy: false,
      everywhere: false,
      items: [packItem('corgi', emoticon: false, sticker: true)],
    );
    await chat(tester, [msg(r'$1', 'hello')], packs: [catPack, dogs]);
    double x(String tip) => tester.getTopLeft(find.byTooltip(tip)).dx;

    await tester.tap(find.byTooltip('Emoji and stickers'));
    await settle(tester);
    await tester.tap(find.text('Stickers'));
    await settle(tester);
    expect(
      x('Cats'),
      lessThan(x('Dogs')),
      reason: 'nothing used yet: room order',
    );

    await tester.tap(find.byTooltip('Dogs'));
    await settle(tester);
    await tester.tap(find.byTooltip(':corgi:'));
    await settle(tester);

    // Sending closed the picker; reopening shows Dogs first.
    await tester.tap(find.byTooltip('Emoji and stickers'));
    await settle(tester);
    expect(x('Dogs'), lessThan(x('Cats')));
  });

  testWidgets('opening a chat warms up the picker\'s first stickers', (
    tester,
  ) async {
    await chat(tester, [msg(r'$1', 'hello')]);
    expect(
      rust.client.mediaRequests.where(
        (r) => r.handle == 'mxc://example.org/parrot',
      ),
      isEmpty,
      reason: 'not while the chat itself opens',
    );
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    final warm = rust.client.mediaRequests
        .where((r) => r.handle == 'mxc://example.org/parrot')
        .toList();
    expect(warm.single.animated, isTrue);
    expect(
      warm.single.maxSize,
      104,
      reason: 'same size the picker tile asks for (1x)',
    );
  });

  testWidgets('still stickers whose every thumbnail is JPEG use the original', (
    tester,
  ) async {
    rust.client
      ..jpegThumbnails = true
      ..jpegAnimatedThumbnails = true;
    await chat(tester, [msg(r'$1', 'hello')], packs: [catPack]);
    await tester.tap(find.byTooltip('Emoji and stickers'));
    await settle(tester);
    await tester.tap(find.text('Stickers'));
    await settle(tester);
    expect(
      rust.client.mediaRequests.where(
        (r) => r.handle == 'mxc://example.org/parrot' && r.maxSize == null,
      ),
      isNotEmpty,
      reason: 'the original keeps the transparency',
    );
    final tile = find.byWidgetPredicate(
      (w) => w is MxcImage && w.semanticLabel == 'parrot',
    );
    expect(
      find.descendant(of: tile, matching: find.byType(AnimatedFrames)),
      findsOneWidget,
    );
  });

  group('custom reactions', () {
    testWidgets('react with any custom emoji from the menu', (tester) async {
      final t = await chat(tester, [msg(r'$1', 'hello')]);
      final at = tester.getCenter(find.text('hello'));
      await tester.tapAt(at, buttons: kSecondaryButton);
      await settle(tester);
      await tester.tap(find.byTooltip('More reactions'));
      await settle(tester);
      final picker = find.byKey(const ValueKey('reaction-picker'));
      expect(picker, findsOneWidget);
      expect(
        find.descendant(of: picker, matching: find.text('Stickers')),
        findsNothing,
        reason: 'stickers are not reactions',
      );
      await tester.tap(
        find.descendant(of: picker, matching: find.text('Custom')),
      );
      await settle(tester);
      await tester.tap(find.byTooltip(':catjam:'));
      await settle(tester);
      expect(t.reactions.single.reaction, 'mxc://example.org/catjam');
      expect(t.reactionShortcodes.single, 'catjam');
      expect(picker, findsNothing);
    });

    testWidgets('standard emoji from the picker too', (tester) async {
      final t = await chat(tester, [msg(r'$1', 'hello')]);
      await tester.longPress(find.text('hello'));
      await settle(tester);
      await tester.tap(find.byTooltip('More reactions'));
      await settle(tester);
      final picker = find.byKey(const ValueKey('reaction-picker'));
      await tester.tap(
        find.descendant(of: picker, matching: find.text('Emoji')),
      );
      await settle(tester);
      await tester.tap(
        find.descendant(of: picker, matching: find.byTooltip('Search')),
      );
      await settle(tester);
      await tester.enterText(
        find.descendant(of: picker, matching: find.byType(TextField)),
        'thumbs',
      );
      await settle(tester);
      await tester.tap(find.descendant(of: picker, matching: find.text('👍')));
      await settle(tester);
      expect(t.reactions.single.reaction, '👍');
      expect(t.reactionShortcodes.single, isNull);
    });

    testWidgets('custom reactions show as images, named and counted', (
      tester,
    ) async {
      final t = await chat(tester, [
        msg(
          r'$1',
          'hello',
          reactions: [
            ReactionCount(
              key: 'mxc://example.org/catjam',
              count: 3,
              own: false,
            ),
          ],
        ),
      ]);
      expect(find.byTooltip(':catjam:'), findsOneWidget);
      expect(find.text(' 3'), findsOneWidget);
      expect(find.text('mxc://example.org/catjam'), findsNothing);
      await tester.tap(find.text(' 3'));
      await settle(tester);
      expect(t.reactions.single.reaction, 'mxc://example.org/catjam');
    });
  });
}

/// Opens the picker's search and types [query].
Future<void> searchPicker(WidgetTester tester, String query) async {
  final picker = find.byType(EmojiPicker);
  await tester.tap(
    find.descendant(of: picker, matching: find.byTooltip('Search')),
  );
  await tester.pump();
  await tester.enterText(
    find.descendant(of: picker, matching: find.byType(TextField)),
    query,
  );
}
