import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';
import '../state/files.dart';
import '../theme.dart';
import 'avatar.dart';
import 'data_saver.dart';
import 'image_viewer.dart';
import 'media_players.dart';
import 'mxc_image.dart';
import 'reaction_picker.dart';
import 'rich_message.dart';
import 'time_format.dart';

/// Reactions offered in the quick-react bar.
const quickReactions = ['👍', '❤️', '😂', '😮', '😢', '🎉'];

/// Actions a message offers; wired to the timeline by the chat view.
class MessageActions {
  const MessageActions({
    required this.onReply,
    required this.onReact,
    required this.onEdit,
    required this.onDelete,
    this.packs,
    this.imageNames = const {},
    this.onOpenUser,
    this.onOpenReply,
    this.onForward,
    this.onShare,
    this.onSelect,
    this.selecting = false,
  });

  /// Forward the message to another chat.
  final void Function(ChatMessage)? onForward;

  /// Share the message with another app (Android's share sheet).
  final void Function(ChatMessage)? onShare;

  /// Select messages, or unselect them (several can be forwarded at once).
  /// A gallery's messages come together, as one unit.
  final void Function(List<ChatMessage>)? onSelect;

  /// Messages are being selected: a tap selects instead of acting.
  final bool selecting;

  /// A sender's name or avatar, or a mention, was tapped.
  final void Function(String userId)? onOpenUser;

  /// A reply's quote was tapped: show the quoted message (by its key).
  final void Function(String key)? onOpenReply;

  final void Function(ChatMessage) onReply;

  /// [reaction] is an emoji, or a custom emoji's `mxc://` URL with its shortcode.
  final void Function(ChatMessage, String reaction, {String? shortcode})
  onReact;
  final void Function(ChatMessage) onEdit;
  final void Function(ChatMessage) onDelete;

  /// Packs for reacting with custom emoji; without, only standard emoji.
  final List<ImagePack> Function()? packs;

  /// Image URL → shortcode, to name custom emoji reactions.
  final Map<String, String> imageNames;
}

/// Whether [m] can be selected: anything that can be copied, shared or
/// forwarded.
bool canSelect(ChatMessage m) => canForward(m) || canShare(m);

/// Sent messages with content: text, media, stickers, locations.
bool canForward(ChatMessage m) =>
    m.key.startsWith(r'$') &&
    const {
      MessageKind.text,
      MessageKind.emote,
      MessageKind.notice,
      MessageKind.image,
      MessageKind.sticker,
      MessageKind.file,
      MessageKind.video,
      MessageKind.audio,
      MessageKind.location,
    }.contains(m.kind);

/// What another app can take: text, or a file (photos, videos, audio, files).
bool canShare(ChatMessage m) => switch (m.kind) {
  MessageKind.text || MessageKind.emote || MessageKind.notice => true,
  MessageKind.image ||
  MessageKind.video ||
  MessageKind.audio ||
  MessageKind.file => m.media != null,
  _ => false,
};

/// Desktops select message text with the mouse at any time. Phones keep the
/// long press for the menu, whose "Select text" makes the bubble selectable.
bool get selectWithMouse => switch (defaultTargetPlatform) {
  TargetPlatform.linux ||
  TargetPlatform.macOS ||
  TargetPlatform.windows => true,
  _ => false,
};

/// One message. [first] / [last] say where it sits in a run of messages from the
/// same sender, which decides the name, avatar and corner rounding.
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.timestamp,
    required this.first,
    required this.last,
    required this.showSender,
    required this.actions,
    this.ownUserId,
    this.readByOthers = false,
    this.showReaders = false,
    this.selected = false,
    this.gallery,
  });

  /// Photos and videos sent together (oldest first, [message] is the
  /// newest), shown as one bubble with a grid.
  final List<ChatMessage>? gallery;

  /// Selected (to forward, share or copy several messages).
  final bool selected;

  /// Own messages: someone else has read up to here (double tick).
  final bool readByOthers;

  /// Show small avatars of the people whose read receipt is on this message
  /// (groups; in direct chats the double tick says it all).
  final bool showReaders;

  /// Mentions of this user are highlighted.
  final String? ownUserId;

  final ChatMessage message;
  final DateTime timestamp;
  final bool first;
  final bool last;

  /// Group chats show names and avatars; direct chats don't need them.
  final bool showSender;
  final MessageActions actions;

  @override
  Widget build(BuildContext context) {
    final m = message;
    if (m.kind == MessageKind.roomEvent) return _RoomEvent(m.text);

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final own = m.isOwn;
    final colors = TesseraColors.of(context);
    final bubbleColor = own ? colors.ownBubble : colors.otherBubble;
    final onBubble = own ? colors.onOwnBubble : colors.onOtherBubble;
    const r = Radius.circular(tileRadius);
    const tight = Radius.circular(tileRadiusTight);
    final radius = BorderRadius.only(
      topLeft: !own && !first ? tight : r,
      bottomLeft: !own && !last ? tight : r,
      topRight: own && !first ? tight : r,
      bottomRight: own && !last ? tight : r,
    );
    // Stickers and big-emoji messages stand on their own, without a bubble.
    final isMedia = m.kind == MessageKind.sticker || m.jumbo;
    // A gallery's reply and caption are on its first message.
    final head = gallery?.first ?? m;

    Widget bubble = Container(
      constraints: const BoxConstraints(maxWidth: 520),
      padding: isMedia
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(10, 6, 10, 4),
      decoration: isMedia
          ? null
          : BoxDecoration(
              color: bubbleColor,
              borderRadius: radius,
              border: own ? null : Border.all(color: colors.otherBorder),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSender && !own && first)
            SelectionContainer.disabled(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: _UserTap(
                  userId: m.senderId,
                  onOpen: actions.onOpenUser,
                  child: Text(
                    m.senderName,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: InitialsAvatar.colorFor(m.senderId),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          if (head.reply != null)
            SelectionContainer.disabled(
              child: _Quote(head.reply!, own: own, onTap: actions.onOpenReply),
            ),
          if (gallery case final items?)
            _Captioned(
              caption: head.caption,
              style: TextStyle(color: onBubble, fontSize: 15, height: 1.35),
              child: _Gallery(
                items: items,
                onMenu: (item, at) => _showMenu(context, at, of: item),
              ),
            )
          else
            _Body(
              message: m,
              color: onBubble,
              ownUserId: ownUserId,
              openUser: actions.onOpenUser,
            ),
          const SizedBox(height: 2),
          SelectionContainer.disabled(
            child: _Meta(
              message: m,
              timestamp: timestamp,
              color: onBubble.withValues(alpha: 0.6),
              read: readByOthers,
            ),
          ),
        ],
      ),
    );

    // Inside an own bubble (filled with the accent) links, quotes, file cards
    // and ticks take the bubble's text colour, or they'd vanish in it.
    if (own && !isMedia) {
      bubble = Theme(data: onAccent(theme, onBubble), child: bubble);
    }

    final reactions = gallery == null ? m.reactions : _mergedReactions();
    // A gallery's photos have menus of their own.
    final selectable = gallery == null && !isMedia;

    final avatarSlot = showSender && !own
        ? SizedBox(
            width: 36,
            child: last
                ? _UserTap(
                    userId: m.senderId,
                    onOpen: actions.onOpenUser,
                    child: InitialsAvatar(
                      name: m.senderName,
                      seed: m.senderId,
                      size: 30,
                      image: m.senderAvatar,
                    ),
                  )
                : null,
          )
        : const SizedBox.shrink();

    final row = Padding(
      padding: EdgeInsets.only(
        left: 12,
        right: 12,
        top: first ? 6 : 1,
        bottom: 1,
      ),
      child: Row(
        mainAxisAlignment: own
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          avatarSlot,
          Flexible(
            child: Column(
              crossAxisAlignment: own
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                if (selectable)
                  _BubbleSelection(
                    onMenu: (at, selection, selectText) => _showMenu(
                      context,
                      at,
                      selection: selection,
                      selectText: selectText,
                    ),
                    onDoubleTap: () => actions.onReact(head, '❤️'),
                    child: bubble,
                  )
                else
                  GestureDetector(
                    onLongPress: () => _showMenu(context, null),
                    onSecondaryTapDown: (d) =>
                        _showMenu(context, d.globalPosition),
                    onDoubleTap: () => actions.onReact(head, '❤️'),
                    child: bubble,
                  ),
                if (reactions.isNotEmpty)
                  _Reactions(
                    reactions: reactions,
                    names: actions.imageNames,
                    onTap: (r) => actions.onReact(_reactionTarget(r), r),
                  ),
                if (showReaders && m.readBy.isNotEmpty) _Readers(m.readBy),
              ],
            ),
          ),
        ],
      ),
    );
    final select = actions.onSelect;
    if (!actions.selecting || select == null) {
      if (!head.canReply || head.kind == MessageKind.deleted) return row;
      return SwipeToReply(
        key: ValueKey('swipe-${head.key}'),
        onReply: () => actions.onReply(head),
        child: row,
      );
    }
    // Selecting: the whole row toggles, nothing inside reacts.
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: ValueKey('select-${head.key}'),
        behavior: HitTestBehavior.opaque,
        onTap: canSelect(m) ? () => select(gallery ?? [m]) : null,
        child: ColoredBox(
          color: selected
              ? scheme.primary.withValues(alpha: 0.12)
              : Colors.transparent,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Icon(
                  selected ? Icons.check_circle : Icons.circle_outlined,
                  size: 22,
                  color: !canSelect(m)
                      ? Colors.transparent
                      : selected
                      ? scheme.primary
                      : scheme.outline,
                ),
              ),
              Expanded(child: IgnorePointer(child: row)),
            ],
          ),
        ),
      ),
    );
  }

  /// A gallery's reactions together: counts added up, own if any is.
  List<ReactionCount> _mergedReactions() {
    final merged = <String, ReactionCount>{};
    for (final item in gallery!) {
      for (final r in item.reactions) {
        final had = merged[r.key];
        merged[r.key] = had == null
            ? r
            : ReactionCount(
                key: r.key,
                count: had.count + r.count,
                own: had.own || r.own,
              );
      }
    }
    return merged.values.toList();
  }

  /// Which message a tap on reaction [r] toggles: in a gallery, the one with
  /// the user's own [r] (to take it back), else the first.
  ChatMessage _reactionTarget(String r) {
    final items = gallery;
    if (items == null) return message;
    return items.firstWhere(
      (m) => m.reactions.any((x) => x.key == r && x.own),
      orElse: () => items.first,
    );
  }

  /// [selection] is the text selected in the bubble, [selectText] makes it
  /// selectable (phones).
  Future<void> _showMenu(
    BuildContext context,
    Offset? at, {
    ChatMessage? of,
    String? selection,
    VoidCallback? selectText,
  }) async {
    final m = of ?? gallery?.first ?? message;
    if (m.kind == MessageKind.deleted) return;
    final items =
        <({String label, IconData icon, VoidCallback run, bool danger})>[
          if (m.canReply)
            (
              label: 'Reply',
              icon: Icons.reply,
              run: () => actions.onReply(m),
              danger: false,
            ),
          if (selection != null && selection.isNotEmpty)
            (
              label: 'Copy selection',
              icon: Icons.content_copy,
              run: () => Clipboard.setData(ClipboardData(text: selection)),
              danger: false,
            ),
          if (m.text.isNotEmpty && m.kind != MessageKind.undecryptable)
            (
              label: 'Copy text',
              icon: Icons.copy_outlined,
              run: () => Clipboard.setData(ClipboardData(text: m.text)),
              danger: false,
            ),
          if (selectText != null &&
              m.text.isNotEmpty &&
              m.kind != MessageKind.undecryptable)
            (
              label: 'Select text',
              icon: Icons.text_fields,
              run: selectText,
              danger: false,
            ),
          if (actions.onForward != null && canForward(m))
            (
              label: 'Forward',
              icon: Icons.shortcut_outlined,
              run: () => actions.onForward!(m),
              danger: false,
            ),
          if (actions.onShare != null && canShare(m))
            (
              label: 'Share',
              icon: Icons.share_outlined,
              run: () => actions.onShare!(m),
              danger: false,
            ),
          if (m.media != null &&
              const {
                MessageKind.image,
                MessageKind.video,
                MessageKind.audio,
                MessageKind.file,
              }.contains(m.kind))
            (
              label: 'Save',
              icon: Icons.download_outlined,
              run: () => saveMedia(context, m),
              danger: false,
            ),
          if (actions.onSelect != null && canSelect(m))
            (
              label: 'Select',
              icon: Icons.check_circle_outline,
              run: () => actions.onSelect!(gallery ?? [m]),
              danger: false,
            ),
          if (m.canEdit)
            (
              label: 'Edit',
              icon: Icons.edit_outlined,
              run: () => actions.onEdit(m),
              danger: false,
            ),
          if (m.isOwn)
            (
              label: 'Delete',
              icon: Icons.delete_outline,
              run: () => actions.onDelete(m),
              danger: true,
            ),
        ];
    final scheme = Theme.of(context).colorScheme;
    // Seven buttons fit a context menu (at most 280 px wide).
    final compact = IconButton.styleFrom(
      fixedSize: const Size.square(38),
      minimumSize: const Size.square(38),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final reactBar = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final r in quickReactions)
            IconButton(
              tooltip: 'React $r',
              onPressed: () {
                Navigator.of(context).pop();
                actions.onReact(m, r);
              },
              icon: Text(r, style: const TextStyle(fontSize: 22)),
              style: compact,
            ),
          IconButton(
            tooltip: 'More reactions',
            onPressed: () async {
              Navigator.of(context).pop();
              final choice = await pickReaction(
                context,
                actions.packs?.call() ?? const [],
                touch: at == null,
              );
              if (choice != null) {
                actions.onReact(
                  m,
                  choice.reaction,
                  shortcode: choice.shortcode,
                );
              }
            },
            icon: const Icon(Icons.add_reaction_outlined),
            style: compact,
          ),
        ],
      ),
    );

    if (at == null) {
      // Touch: a bottom sheet with the reaction bar on top.
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        // As tall as the actions need; they scroll on a small screen.
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (m.isOwn || m.kind != MessageKind.roomEvent) reactBar,
                for (final i in items)
                  ListTile(
                    leading: Icon(
                      i.icon,
                      color: i.danger ? scheme.error : null,
                    ),
                    title: Text(
                      i.label,
                      style: TextStyle(color: i.danger ? scheme.error : null),
                    ),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      i.run();
                    },
                  ),
              ],
            ),
          ),
        ),
      );
      return;
    }

    // Mouse: a context menu at the pointer.
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    await showMenu<void>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          enabled: false,
          padding: EdgeInsets.zero,
          child: reactBar,
        ),
        const PopupMenuDivider(),
        for (final i in items)
          PopupMenuItem(
            onTap: i.run,
            child: Row(
              children: [
                Icon(i.icon, size: 20, color: i.danger ? scheme.error : null),
                const SizedBox(width: 12),
                Text(
                  i.label,
                  style: TextStyle(color: i.danger ? scheme.error : null),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// A bubble's gestures, and its text selection.
///
/// With a mouse the text is always selectable (drag, double click for a word,
/// Ctrl+C), and a right click opens the message menu, which then offers to copy
/// what is selected. On phones a long press opens the menu; its "Select text"
/// makes the bubble selectable in place, all of it selected, with handles and
/// the system's copy toolbar, until a tap elsewhere.
class _BubbleSelection extends StatefulWidget {
  const _BubbleSelection({
    required this.onMenu,
    required this.onDoubleTap,
    required this.child,
  });

  /// Opens the menu at a right click's position (null: long press), with the
  /// selected text, and a way to start selecting (phones).
  final void Function(Offset? at, String? selection, VoidCallback? selectText)
  onMenu;
  final VoidCallback onDoubleTap;
  final Widget child;

  @override
  State<_BubbleSelection> createState() => _BubbleSelectionState();
}

class _BubbleSelectionState extends State<_BubbleSelection> {
  final _area = GlobalKey<SelectionAreaState>();
  String? _selection;

  /// Phones: the bubble is selectable right now.
  bool _selecting = false;

  Timer? _selectAll;

  @override
  void dispose() {
    _selectAll?.cancel();
    super.dispose();
  }

  void _startSelecting() {
    setState(() => _selecting = true);
    // The text registers as selectable at the end of the frame that builds
    // the area (nested containers in microtasks): select it all after that.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _selectAll = Timer(Duration.zero, () {
        if (!mounted || !_selecting) return;
        _area.currentState?.selectableRegion.selectAll(
          SelectionChangedCause.toolbar,
        );
      });
    });
  }

  void _stopSelecting() {
    if (!_selecting || !mounted) return;
    setState(() => _selecting = false);
    _selection = null;
  }

  void _changed(SelectedContent? c) {
    final had = _selection?.isNotEmpty ?? false;
    _selection = c?.plainText;
    // A tap in the text (or Copy) leaves nothing selected: done.
    if (_selecting && had && (_selection?.isEmpty ?? true)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _stopSelecting());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (selectWithMouse) {
      return GestureDetector(
        onLongPress: () => widget.onMenu(null, _selection, null),
        onDoubleTap: widget.onDoubleTap,
        child: Listener(
          // On pointer down: the selection may collapse once the click lands.
          onPointerDown: (e) {
            if (e.kind == PointerDeviceKind.mouse &&
                e.buttons & kSecondaryMouseButton != 0) {
              widget.onMenu(e.position, _selection, null);
            }
          },
          child: SelectionArea(
            onSelectionChanged: (c) => _selection = c?.plainText,
            // The message menu takes the place of the text toolbar.
            contextMenuBuilder: (_, _) => const SizedBox.shrink(),
            child: widget.child,
          ),
        ),
      );
    }
    if (!_selecting) {
      return GestureDetector(
        onLongPress: () => widget.onMenu(null, null, _startSelecting),
        // A mouse on a phone or tablet.
        onSecondaryTapDown: (d) =>
            widget.onMenu(d.globalPosition, null, _startSelecting),
        onDoubleTap: widget.onDoubleTap,
        child: widget.child,
      );
    }
    // Handles and toolbar belong to the same tap region group.
    return TapRegion(
      groupId: SelectableRegion,
      onTapOutside: (_) => _stopSelecting(),
      child: SelectionArea(
        key: _area,
        onSelectionChanged: _changed,
        child: widget.child,
      ),
    );
  }
}

/// Opens [userId]'s profile on tap, with a pointer cursor.
class _UserTap extends StatelessWidget {
  const _UserTap({
    required this.userId,
    required this.onOpen,
    required this.child,
  });
  final String userId;
  final void Function(String)? onOpen;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final open = onOpen;
    if (open == null) return child;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(onTap: () => open(userId), child: child),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({
    required this.message,
    required this.color,
    this.ownUserId,
    this.openUser,
  });

  final String? ownUserId;
  final void Function(String)? openUser;

  final ChatMessage message;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final base = TextStyle(color: color, fontSize: 15, height: 1.35);
    final muted = base.copyWith(
      fontStyle: FontStyle.italic,
      color: color.withValues(alpha: 0.7),
    );
    switch (m.kind) {
      case MessageKind.text:
      case MessageKind.notice:
        // Selectable through [_BubbleSelection].
        return RichMessage(
          blocks: m.rich,
          jumbo: m.jumbo,
          ownUserId: ownUserId,
          openUser: openUser,
          style: m.kind == MessageKind.notice
              ? base.copyWith(fontSize: 14)
              : base,
        );
      case MessageKind.emote:
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '* ${m.senderName} ',
              style: base.copyWith(fontStyle: FontStyle.italic),
            ),
            Flexible(
              child: RichMessage(
                blocks: m.rich,
                ownUserId: ownUserId,
                openUser: openUser,
                style: base.copyWith(fontStyle: FontStyle.italic),
              ),
            ),
          ],
        );
      case MessageKind.deleted:
        return _IconLine(Icons.block, 'Message deleted', muted);
      case MessageKind.undecryptable:
        return _IconLine(
          Icons.lock_clock_outlined,
          'Waiting for this message’s key',
          muted,
        );
      case MessageKind.image:
        return _Captioned(
          caption: m.caption,
          style: base,
          child: _Media(
            message: m,
            maxBox: 280,
            onTap: () => openImageViewer(context, m),
          ),
        );
      case MessageKind.sticker:
        return _Media(message: m, maxBox: 160, animated: true);
      case MessageKind.video:
        return _Captioned(
          caption: m.caption,
          style: base,
          child: VideoTile(message: m),
        );
      case MessageKind.audio:
        return _Captioned(
          caption: m.caption,
          style: base,
          child: AudioTile(message: m, color: color),
        );
      case MessageKind.file:
        return _Captioned(
          caption: m.caption,
          style: base,
          child: FileCard(message: m, color: color),
        );
      case MessageKind.location:
        return _IconLine(Icons.place_outlined, m.text, base);
      case MessageKind.unsupported:
      case MessageKind.roomEvent:
        return _IconLine(
          Icons.help_outline,
          'This message can’t be shown yet',
          muted,
        );
    }
  }
}

/// Text sent with a photo or file, below it.
class _Captioned extends StatelessWidget {
  const _Captioned({
    required this.caption,
    required this.style,
    required this.child,
  });

  final String? caption;
  final TextStyle style;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final text = caption;
    if (text == null || text.isEmpty) return child;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        child,
        Padding(
          padding: const EdgeInsets.only(top: 6, left: 2, right: 2),
          child: Text(text, style: style),
        ),
      ],
    );
  }
}

/// A received or sent file: icon, name, size and type. Tapping saves it to the
/// downloads folder and opens it.
class FileCard extends StatelessWidget {
  const FileCard({super.key, required this.message, required this.color});

  final ChatMessage message;
  final Color color;

  IconData get _icon => switch (message.kind) {
    MessageKind.video => Icons.movie_outlined,
    MessageKind.audio => Icons.audiotrack_outlined,
    _ => switch (message.mimetype?.split('/').first) {
      'image' => Icons.image_outlined,
      'text' => Icons.description_outlined,
      _ when message.mimetype == 'application/pdf' =>
        Icons.picture_as_pdf_outlined,
      _ when message.mimetype?.contains('zip') ?? false =>
        Icons.folder_zip_outlined,
      _ => Icons.insert_drive_file_outlined,
    },
  };

  Future<void> _open(BuildContext context, Downloads downloads) async {
    final handle = message.media;
    if (handle == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (!await allowDownload(context, downloads, message)) return;
    try {
      await downloads.open(handle, message.text);
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Could not open ${message.text}: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = message;
    final downloads = DownloadsScope.maybeOf(context);
    final size = m.size;
    final details = [
      if (size != null) formatBytes(size.toInt()),
      fileTypeLabel(m.text, m.mimetype),
    ].join(' · ');
    Widget card(bool saving) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            shape: BoxShape.circle,
          ),
          alignment: Alignment.center,
          child: saving
              ? SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              : Icon(_icon, size: 22, color: color),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                m.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                details,
                style: TextStyle(
                  color: color.withValues(alpha: 0.7),
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 4),
      ],
    );
    final handle = m.media;
    if (downloads == null || handle == null) return card(false);
    return Semantics(
      button: true,
      label: 'Open ${m.text}',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(tileRadius),
        onTap: () => _open(context, downloads),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: ListenableBuilder(
            listenable: downloads,
            builder: (context, _) => card(downloads.isSaving(handle)),
          ),
        ),
      ),
    );
  }
}

class _IconLine extends StatelessWidget {
  const _IconLine(this.icon, this.text, this.style);
  final IconData icon;
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 18, color: style.color),
      const SizedBox(width: 6),
      Flexible(child: Text(text, style: style)),
    ],
  );
}

/// A photo or sticker, sized from its declared dimensions so the layout doesn't
/// jump when it loads. Shows a tinted box with the caption until then.
class _Media extends StatelessWidget {
  const _Media({
    required this.message,
    required this.maxBox,
    this.animated = false,
    this.onTap,
    this.box,
    this.radius = tileRadius,
  });

  final ChatMessage message;
  final double maxBox;
  final bool animated;
  final VoidCallback? onTap;

  /// A fixed size (a gallery tile), filled and cropped; else the picture's
  /// own shape, at most [maxBox].
  final Size? box;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final scheme = Theme.of(context).colorScheme;
    var w = (m.width ?? 240).toDouble();
    var h = (m.height ?? 180).toDouble();
    final scale = [1.0, maxBox / w, maxBox / h].reduce((a, b) => a < b ? a : b);
    w = (w * scale).clamp(80, maxBox);
    h = (h * scale).clamp(80, maxBox);
    if (box case final box?) {
      w = box.width;
      h = box.height;
    }
    final placeholder = Container(
      color: animated ? null : scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(6),
      child: Text(
        m.text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
      ),
    );
    final handle = m.thumbnail ?? m.media;
    final px = (maxBox * MediaQuery.devicePixelRatioOf(context)).ceil();
    final image = handle == null
        ? SizedBox(width: w, height: h, child: placeholder)
        : MxcImage(
            transparent: animated,
            handle: handle,
            maxSize: px,
            animated: animated,
            width: w,
            height: h,
            fit: animated ? BoxFit.contain : BoxFit.cover,
            placeholder: placeholder,
            semanticLabel: m.text,
          );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: onTap == null
          ? image
          : GestureDetector(onTap: onTap, child: image),
    );
  }
}

/// Photos and videos sent together, as a grid: up to four in two columns,
/// more in three; a remainder fills the first row. Each tile opens its photo
/// or video; a long press (right click) opens that message's menu.
class _Gallery extends StatelessWidget {
  const _Gallery({required this.items, required this.onMenu});
  final List<ChatMessage> items;
  final void Function(ChatMessage item, Offset? at) onMenu;

  static const width = 280.0;
  static const gap = 3.0;

  /// Tiles per row, top to bottom.
  static List<int> rows(int n) {
    final columns = n <= 4 ? 2 : 3;
    final rest = n % columns;
    return [if (rest > 0) rest, for (var i = 0; i < n ~/ columns; i++) columns];
  }

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    var i = 0;
    for (final count in rows(items.length)) {
      final w = (width - gap * (count - 1)) / count;
      final h = count == 1 ? 180.0 : w;
      children.add(
        Padding(
          padding: EdgeInsets.only(top: children.isEmpty ? 0 : gap),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var k = 0; k < count; k++, i++)
                Padding(
                  padding: EdgeInsets.only(left: k == 0 ? 0 : gap),
                  child: _tile(context, items[i], Size(w, h)),
                ),
            ],
          ),
        ),
      );
    }
    return ClipRRect(
      key: const ValueKey('gallery'),
      borderRadius: BorderRadius.circular(tileRadius),
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }

  Widget _tile(BuildContext context, ChatMessage m, Size box) {
    final tile = m.kind == MessageKind.video
        ? VideoTile(message: m, box: box, radius: 0)
        : _Media(
            message: m,
            maxBox: width,
            box: box,
            radius: 0,
            onTap: () => openImageViewer(context, m),
          );
    return GestureDetector(
      key: ValueKey('tile-${m.key}'),
      onLongPress: () => onMenu(m, null),
      onSecondaryTapDown: (d) => onMenu(m, d.globalPosition),
      child: tile,
    );
  }
}

class _Quote extends StatelessWidget {
  const _Quote(this.reply, {required this.own, this.onTap});
  final ReplyQuote reply;
  final bool own;
  final void Function(String key)? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = own ? scheme.primary : scheme.tertiary;
    final quote = Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(tileRadiusTight * 2),
        border: Border(left: BorderSide(color: accent, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            reply.senderName ?? 'Reply',
            style: TextStyle(
              color: accent,
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
            ),
          ),
          Text(
            reply.text ?? 'Original message not loaded',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
          ),
        ],
      ),
    );
    final tap = onTap;
    if (tap == null) return quote;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: ValueKey('quote-${reply.key}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => tap(reply.key),
        child: quote,
      ),
    );
  }
}

/// Small avatars of who has read up to this message: at most three, then "+N".
class _Readers extends StatelessWidget {
  const _Readers(this.readers);
  final List<Reader> readers;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const size = 16.0;
    final shown = readers.take(3).toList();
    final names = readers.map((r) => r.name).join(', ');
    return Tooltip(
      message: 'Read by $names',
      child: Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: size + (shown.length - 1) * (size * 0.6),
              height: size,
              child: Stack(
                children: [
                  for (final (i, r) in shown.indexed)
                    Positioned(
                      left: i * size * 0.6,
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: theme.colorScheme.surface,
                            width: 1,
                          ),
                        ),
                        child: InitialsAvatar(
                          name: r.name,
                          seed: r.userId,
                          size: size - 2,
                          image: r.avatarUrl,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (readers.length > 3)
              Padding(
                padding: const EdgeInsets.only(left: 3),
                child: Text(
                  '+${readers.length - 3}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta({
    required this.message,
    required this.timestamp,
    required this.color,
    this.read = false,
  });
  final ChatMessage message;
  final DateTime timestamp;
  final Color color;
  final bool read;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(color: color, fontSize: 11);
    final m = message;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (m.edited) Text('edited · ', style: style),
        Text(clockTime(timestamp), style: style),
        if (m.isOwn) ...[
          const SizedBox(width: 4),
          switch (m.delivery) {
            DeliveryState.sending => Icon(
              Icons.schedule,
              size: 13,
              color: color,
              semanticLabel: 'Sending',
            ),
            DeliveryState.sent when read => Icon(
              Icons.done_all,
              size: 14,
              color: Theme.of(context).colorScheme.primary,
              semanticLabel: 'Read',
            ),
            DeliveryState.sent => Icon(
              Icons.check,
              size: 13,
              color: color,
              semanticLabel: 'Sent',
            ),
            DeliveryState.failed => Icon(
              Icons.error_outline,
              size: 14,
              color: Theme.of(context).colorScheme.error,
              semanticLabel: 'Not sent',
            ),
          },
        ],
      ],
    );
  }
}

class _Reactions extends StatelessWidget {
  const _Reactions({
    required this.reactions,
    required this.names,
    required this.onTap,
  });
  final List<ReactionCount> reactions;
  final Map<String, String> names;
  final void Function(String) onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(fontSize: 13, color: scheme.onSurface);
    final px = (20 * MediaQuery.devicePixelRatioOf(context)).ceil();
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final r in reactions)
            Material(
              color: r.own
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tileRadius),
                side: BorderSide(
                  color: r.own ? scheme.primary : Colors.transparent,
                  width: 1.2,
                ),
              ),
              child: InkWell(
                customBorder: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(tileRadius),
                ),
                onTap: () => onTap(r.key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  child: r.key.startsWith('mxc://')
                      ? _CustomReaction(
                          url: r.key,
                          name: names[r.key],
                          count: r.count,
                          px: px,
                          style: style,
                        )
                      : Text(
                          r.count > 1 ? '${r.key} ${r.count}' : r.key,
                          style: style,
                        ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A custom emoji reaction: its image (animated if it is), and the count.
class _CustomReaction extends StatelessWidget {
  const _CustomReaction({
    required this.url,
    required this.name,
    required this.count,
    required this.px,
    required this.style,
  });

  final String url;
  final String? name;
  final int count;
  final int px;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final label = name == null ? 'Custom emoji' : ':$name:';
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MxcImage(
          transparent: true,
          handle: url,
          maxSize: px,
          animated: true,
          width: 20,
          height: 20,
          fit: BoxFit.contain,
          semanticLabel: label,
          placeholder: const SizedBox.square(dimension: 20),
        ),
        if (count > 1) Text(' $count', style: style),
      ],
    );
    return name == null ? row : Tooltip(message: label, child: row);
  }
}

class _RoomEvent extends StatelessWidget {
  const _RoomEvent(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// [theme] for content on a bubble filled with the accent, whose text is [on].
ThemeData onAccent(ThemeData theme, Color on) => theme.copyWith(
  colorScheme: theme.colorScheme.copyWith(
    primary: on,
    tertiary: on,
    onSurface: on,
    onSurfaceVariant: on.withValues(alpha: 0.78),
    surfaceContainerHighest: on.withValues(alpha: 0.14),
    tertiaryContainer: on.withValues(alpha: 0.22),
    onTertiaryContainer: on,
  ),
);

/// Drag a message to the right to reply to it (touch, mouse or trackpad).
/// Past [threshold] a reply arrow fills in and a tick of haptics confirms;
/// letting go there starts the reply, the message springs back either way.
class SwipeToReply extends StatefulWidget {
  const SwipeToReply({super.key, required this.onReply, required this.child});

  final VoidCallback onReply;
  final Widget child;

  static const threshold = 64.0;
  static const _max = 88.0;

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply>
    with SingleTickerProviderStateMixin {
  late final _offset = AnimationController(
    vsync: this,
    upperBound: SwipeToReply._max,
    duration: const Duration(milliseconds: 180),
  );
  double _drag = 0;

  bool get _armed => _offset.value >= SwipeToReply.threshold;

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  void _start(DragStartDetails _) {
    _offset.stop();
    _drag = _offset.value;
  }

  void _update(DragUpdateDetails d) {
    final wasArmed = _armed;
    _drag = (_drag + d.delta.dx).clamp(0.0, double.infinity);
    // Follows the finger up to the threshold, then gets stiffer.
    final over = _drag - SwipeToReply.threshold;
    _offset.value = over <= 0
        ? _drag
        : SwipeToReply.threshold +
              (SwipeToReply._max - SwipeToReply.threshold) *
                  (1 - 1 / (1 + over / 60));
    if (_armed && !wasArmed) HapticFeedback.lightImpact();
  }

  void _end([DragEndDetails? _]) {
    if (_armed) widget.onReply();
    _offset.animateBack(0, curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      // A mouse drag selects text instead.
      supportedDevices: const {
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
        PointerDeviceKind.trackpad,
      },
      onHorizontalDragStart: _start,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: _end,
      child: AnimatedBuilder(
        animation: _offset,
        child: widget.child,
        builder: (context, child) {
          final dx = _offset.value;
          final progress = (dx / SwipeToReply.threshold).clamp(0.0, 1.0);
          return Stack(
            alignment: Alignment.centerLeft,
            children: [
              if (dx > 0)
                Positioned(
                  left: 12,
                  child: Opacity(
                    opacity: progress,
                    child: Transform.scale(
                      scale: 0.6 + 0.4 * progress,
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _armed
                              ? scheme.primary
                              : scheme.surfaceContainerHighest,
                        ),
                        child: Icon(
                          Icons.reply,
                          size: 18,
                          color: _armed
                              ? scheme.onPrimary
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              Transform.translate(offset: Offset(dx, 0), child: child),
            ],
          );
        },
      ),
    );
  }
}
