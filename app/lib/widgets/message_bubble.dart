import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';
import 'avatar.dart';
import 'mxc_image.dart';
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
  });

  final void Function(ChatMessage) onReply;
  final void Function(ChatMessage, String reaction) onReact;
  final void Function(ChatMessage) onEdit;
  final void Function(ChatMessage) onDelete;
}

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
  });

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
    final bubbleColor = own
        ? scheme.primaryContainer
        : scheme.surfaceContainerHigh;
    final onBubble = own ? scheme.onPrimaryContainer : scheme.onSurface;
    const r = Radius.circular(18);
    const tight = Radius.circular(5);
    final radius = BorderRadius.only(
      topLeft: !own && !first ? tight : r,
      bottomLeft: !own && !last ? tight : r,
      topRight: own && !first ? tight : r,
      bottomRight: own && !last ? tight : r,
    );
    // Stickers and big-emoji messages stand on their own, without a bubble.
    final isMedia = m.kind == MessageKind.sticker || m.jumbo;

    final bubble = Container(
      constraints: const BoxConstraints(maxWidth: 520),
      padding: isMedia
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(12, 8, 12, 6),
      decoration: isMedia
          ? null
          : BoxDecoration(color: bubbleColor, borderRadius: radius),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSender && !own && first)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                m.senderName,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: InitialsAvatar.colorFor(m.senderId),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          if (m.reply != null) _Quote(m.reply!, own: own),
          _Body(message: m, color: onBubble, ownUserId: ownUserId),
          const SizedBox(height: 2),
          _Meta(
            message: m,
            timestamp: timestamp,
            color: onBubble.withValues(alpha: 0.6),
            read: readByOthers,
          ),
        ],
      ),
    );

    final avatarSlot = showSender && !own
        ? SizedBox(
            width: 36,
            child: last
                ? InitialsAvatar(
                    name: m.senderName,
                    seed: m.senderId,
                    size: 30,
                    image: m.senderAvatar,
                  )
                : null,
          )
        : const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.only(
        left: 12,
        right: 12,
        top: first ? 8 : 1.5,
        bottom: 1.5,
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
                GestureDetector(
                  onLongPress: () => _showMenu(context, null),
                  onSecondaryTapDown: (d) =>
                      _showMenu(context, d.globalPosition),
                  onDoubleTap: () => actions.onReact(m, '❤️'),
                  child: bubble,
                ),
                if (m.reactions.isNotEmpty)
                  _Reactions(message: m, onTap: (r) => actions.onReact(m, r)),
                if (showReaders && m.readBy.isNotEmpty) _Readers(m.readBy),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showMenu(BuildContext context, Offset? at) async {
    final m = message;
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
          if (m.text.isNotEmpty && m.kind != MessageKind.undecryptable)
            (
              label: 'Copy text',
              icon: Icons.copy_outlined,
              run: () => Clipboard.setData(ClipboardData(text: m.text)),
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
    final reactBar = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
            ),
        ],
      ),
    );

    if (at == null) {
      // Touch: a bottom sheet with the reaction bar on top.
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (m.isOwn || m.kind != MessageKind.roomEvent) reactBar,
              for (final i in items)
                ListTile(
                  leading: Icon(i.icon, color: i.danger ? scheme.error : null),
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

class _Body extends StatelessWidget {
  const _Body({required this.message, required this.color, this.ownUserId});

  final String? ownUserId;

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
        // Not selectable: selection would swallow the long-press that opens the menu.
        return RichMessage(
          blocks: m.rich,
          jumbo: m.jumbo,
          ownUserId: ownUserId,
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
        return _Media(
          message: m,
          maxBox: 280,
          onTap: () => openImageViewer(context, m),
        );
      case MessageKind.sticker:
        return _Media(message: m, maxBox: 160, animated: true);
      case MessageKind.file:
        return _IconLine(Icons.insert_drive_file_outlined, m.text, base);
      case MessageKind.video:
        return _IconLine(Icons.movie_outlined, m.text, base);
      case MessageKind.audio:
        return _IconLine(
          Icons.mic_none,
          m.text.isEmpty ? 'Voice message' : m.text,
          base,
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
  });

  final ChatMessage message;
  final double maxBox;
  final bool animated;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final scheme = Theme.of(context).colorScheme;
    var w = (m.width ?? 240).toDouble();
    var h = (m.height ?? 180).toDouble();
    final scale = [1.0, maxBox / w, maxBox / h].reduce((a, b) => a < b ? a : b);
    w = (w * scale).clamp(80, maxBox);
    h = (h * scale).clamp(80, maxBox);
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
      borderRadius: BorderRadius.circular(12),
      child: onTap == null
          ? image
          : GestureDetector(onTap: onTap, child: image),
    );
  }
}

/// Full-screen photo with pinch/scroll zoom; loads the original, not a thumbnail.
void openImageViewer(BuildContext context, ChatMessage m) {
  final handle = m.media;
  if (handle == null) return;
  Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black,
      pageBuilder: (context, _, _) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          foregroundColor: Colors.white,
          title: Text(m.text, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        body: InteractiveViewer(
          maxScale: 6,
          child: Center(
            child: MxcImage(
              handle: handle,
              fit: BoxFit.contain,
              semanticLabel: m.text,
              placeholder: const Center(child: CircularProgressIndicator()),
            ),
          ),
        ),
      ),
      transitionsBuilder: (context, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

class _Quote extends StatelessWidget {
  const _Quote(this.reply, {required this.own});
  final ReplyQuote reply;
  final bool own;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = own ? scheme.primary : scheme.tertiary;
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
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
  const _Reactions({required this.message, required this.onTap});
  final ChatMessage message;
  final void Function(String) onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final r in message.reactions)
            Material(
              color: r.own
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
              shape: StadiumBorder(
                side: BorderSide(
                  color: r.own ? scheme.primary : Colors.transparent,
                  width: 1.2,
                ),
              ),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: () => onTap(r.key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  child: Text(
                    r.count > 1 ? '${r.key} ${r.count}' : r.key,
                    style: TextStyle(fontSize: 13, color: scheme.onSurface),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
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
