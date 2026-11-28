import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../state/session.dart';
import '../widgets/avatar.dart';
import '../widgets/time_format.dart';
import 'chat_view.dart';

/// Wide windows show the chat list and the open chat side by side.
const twoPaneMinWidth = 720.0;

/// The logged-in home: chat list, plus the open chat on wide screens.
class ChatListScreen extends StatefulWidget {
  const ChatListScreen({super.key, required this.session});

  final SessionController session;

  @override
  State<ChatListScreen> createState() => _ChatListScreenState();
}

class _ChatListScreenState extends State<ChatListScreen> {
  // Created once: every `watchRooms()` call starts a new watcher in Rust.
  late final TesseraClient client = widget.session.client!;
  late final Stream<List<ChatListEntry>> _rooms = client.watchRooms();

  /// The chat open in the right pane (wide layout only).
  String? _openId;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ChatListEntry>>(
      stream: _rooms,
      builder: (context, snap) => LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= twoPaneMinWidth;
          final rooms = snap.data;
          final list = _ChatList(
            session: widget.session,
            client: client,
            rooms: rooms,
            error: snap.error,
            selectedId: wide ? _openId : null,
            onOpen: (room) =>
                wide ? setState(() => _openId = room.id) : _push(context, room),
          );
          if (!wide) return list;

          final open = rooms?.where((r) => r.id == _openId).firstOrNull;
          final listWidth = (constraints.maxWidth * 0.32).clamp(300.0, 400.0);
          return Row(
            children: [
              SizedBox(width: listWidth, child: list),
              VerticalDivider(
                width: 1,
                color: Theme.of(context).dividerColor.withValues(alpha: 0.4),
              ),
              Expanded(
                child: open == null
                    ? const _NoChatOpen()
                    : ChatView(
                        key: ValueKey(open.id),
                        client: client,
                        room: open,
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _push(BuildContext context, ChatListEntry room) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(client: client, room: room),
      ),
    );
  }
}

class _ChatList extends StatelessWidget {
  const _ChatList({
    required this.session,
    required this.client,
    required this.rooms,
    required this.error,
    required this.selectedId,
    required this.onOpen,
  });

  final SessionController session;
  final TesseraClient client;
  final List<ChatListEntry>? rooms;
  final Object? error;
  final String? selectedId;
  final void Function(ChatListEntry) onOpen;

  @override
  Widget build(BuildContext context) {
    final rooms = this.rooms;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Chats',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            itemBuilder: (_) => [
              PopupMenuItem(enabled: false, child: Text(client.userId())),
              const PopupMenuItem(value: 'logout', child: Text('Sign out')),
            ],
            onSelected: (v) {
              if (v == 'logout') session.logout();
            },
          ),
        ],
      ),
      body: switch ((error, rooms)) {
        (final Object e, _) => Center(child: Text('Could not load chats: $e')),
        (_, null) => const Center(child: CircularProgressIndicator()),
        (_, final List<ChatListEntry> r) when r.isEmpty => const _EmptyState(),
        (_, final List<ChatListEntry> r) => ListView.builder(
          itemCount: r.length,
          itemBuilder: (context, i) => _ChatTile(
            room: r[i],
            selected: r[i].id == selectedId,
            onTap: () => onOpen(r[i]),
          ),
        ),
      },
      floatingActionButton: FloatingActionButton(
        onPressed: () {},
        tooltip: 'New chat',
        child: const Icon(Icons.edit_outlined),
      ),
    );
  }
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({
    required this.room,
    required this.selected,
    required this.onTap,
  });

  final ChatListEntry room;
  final bool selected;
  final VoidCallback onTap;

  /// "Alice: see you" in groups, "You: ok" for own messages, plain text in DMs.
  String get _subtitle {
    if (room.isInvite) return 'Invitation';
    final text = room.lastMessage;
    if (text == null) return room.isDirect ? 'Direct message' : 'Group';
    final sender = room.lastMessageSender;
    if (sender == null) return text;
    if (sender.isEmpty) return 'You: $text';
    return room.isDirect ? text : '$sender: $text';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final unread = room.unreadMessages > 0;
    return ListTile(
      selected: selected,
      selectedTileColor: theme.colorScheme.secondaryContainer.withValues(
        alpha: 0.6,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: InitialsAvatar(
        name: room.name,
        seed: room.id,
        image: room.avatarUrl,
      ),
      title: Text(
        room.name.isEmpty ? 'Unnamed chat' : room.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: unread ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Text(
        _subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: unread
              ? theme.colorScheme.onSurface
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            room.lastActivity == null
                ? ''
                : shortStamp(
                    DateTime.fromMillisecondsSinceEpoch(
                      room.lastActivity!.toInt(),
                    ),
                  ),
            style: theme.textTheme.labelSmall?.copyWith(
              color: unread
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          if (unread)
            Badge(
              label: Text(
                room.unreadMessages > 99 ? '99+' : '${room.unreadMessages}',
              ),
              backgroundColor: room.unreadMentions > 0
                  ? theme.colorScheme.error
                  : theme.colorScheme.primary,
            ),
        ],
      ),
      onTap: onTap,
    );
  }
}

class _NoChatOpen extends StatelessWidget {
  const _NoChatOpen();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerLowest,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.forum_outlined,
              size: 56,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text('Pick a chat to start', style: theme.textTheme.titleMedium),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.chat_bubble_outline,
            size: 56,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text('No chats yet', style: theme.textTheme.titleMedium),
        ],
      ),
    );
  }
}
