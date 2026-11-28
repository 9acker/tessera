import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../state/session.dart';
import '../widgets/avatar.dart';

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

  SessionController get session => widget.session;

  @override
  Widget build(BuildContext context) {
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
      body: StreamBuilder<List<ChatListEntry>>(
        stream: _rooms,
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(child: Text('Could not load chats: ${snap.error}'));
          }
          final rooms = snap.data;
          if (rooms == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (rooms.isEmpty) return const _EmptyState();
          return ListView.builder(
            itemCount: rooms.length,
            itemBuilder: (context, i) => _ChatTile(room: rooms[i]),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () {},
        tooltip: 'New chat',
        child: const Icon(Icons.edit_outlined),
      ),
    );
  }
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({required this.room});

  final ChatListEntry room;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final unread = room.unreadMessages > 0;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: InitialsAvatar(name: room.name, seed: room.id),
      title: Text(
        room.name.isEmpty ? 'Unnamed chat' : room.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: unread ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Text(
        room.isInvite
            ? 'Invitation'
            : (room.isDirect ? 'Direct message' : 'Group'),
        maxLines: 1,
        style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            _formatTime(room.lastActivity),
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
      onTap: () {},
    );
  }

  static String _formatTime(int? ms) {
    if (ms == null) return '';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }
    if (now.difference(t).inDays < 7) {
      return const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday -
          1];
    }
    return '${t.day}.${t.month}.${t.year % 100}';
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
