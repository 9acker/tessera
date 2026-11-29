import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../perf.dart';
import '../src/rust/api/client.dart';
import '../state/security.dart';
import '../state/session.dart';
import '../widgets/avatar.dart';
import '../widgets/time_format.dart';
import 'chat_view.dart';
import 'new_chat_screen.dart';
import 'security_screens.dart';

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
  late final Stream<List<ChatListEntry>> _rooms = client.watchRooms().map((
    rooms,
  ) {
    if (!_firstListShown && rooms.isNotEmpty) {
      _firstListShown = true;
      Perf.mark(
        'chat list shown',
        Perf.appStart,
        extra: ' (${rooms.length} chats)',
      );
    }
    return rooms;
  });
  bool _firstListShown = false;

  /// The chat open in the right pane (wide layout only).
  String? _openId;

  /// A chat to open once it shows up in the list (new chats arrive with the next
  /// sync) and isn't an invitation anymore.
  String? _pendingOpen;

  /// Whether [_pendingOpen] may be an invitation (opened from a notification).
  bool _pendingMayInvite = false;

  /// The chat pushed on top (narrow layout only).
  String? _pushedId;

  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.session.security?.addListener(_offerConfirmation);
    widget.session.notifications?.openRequests.addListener(
      _openFromNotification,
    );
  }

  /// A notification was clicked: show its chat (once it's listed).
  void _openFromNotification() {
    final requests = widget.session.notifications?.openRequests;
    final room = requests?.value;
    if (room == null) return;
    requests!.value = null;
    // On phones, go back to the list first so the chat opens on top of it.
    if (_pushedId != null && _pushedId != room) {
      Navigator.of(context).popUntil((r) => r.isFirst);
    }
    if (_pushedId == room) return;
    setState(() {
      _pendingOpen = room;
      _pendingMayInvite = true;
    });
  }

  @override
  void dispose() {
    widget.session.security?.removeListener(_offerConfirmation);
    widget.session.notifications?.openRequests.removeListener(
      _openFromNotification,
    );
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// Right after signing in, ask once to confirm the new session.
  void _offerConfirmation() {
    final security = widget.session.security;
    if (security == null ||
        !widget.session.freshLogin ||
        security.info == null) {
      return;
    }
    widget.session.freshLogin = false;
    if (!security.needsConfirmation) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) openConfirmIdentity(context, widget.session);
    });
  }

  @override
  Widget build(BuildContext context) {
    // Ctrl+K (Cmd+K) jumps to the search field from anywhere.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _searchFocus.requestFocus,
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            _searchFocus.requestFocus,
      },
      // Receives keys even before anything else has focus (right after start).
      child: Focus(autofocus: true, child: _content(context)),
    );
  }

  Widget _content(BuildContext context) {
    return StreamBuilder<List<ChatListEntry>>(
      stream: _rooms,
      builder: (context, snap) => LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= twoPaneMinWidth;
          final rooms = snap.data;
          _openPendingWhenListed(context, rooms, wide: wide);
          widget.session.notifications?.visibleRoom = wide
              ? _openId
              : _pushedId;
          final list = _ChatList(
            session: widget.session,
            client: client,
            rooms: rooms,
            error: snap.error,
            selectedId: wide ? _openId : null,
            search: _search,
            searchFocus: _searchFocus,
            onOpen: (room) =>
                wide ? setState(() => _openId = room.id) : _push(context, room),
            onNewChat: () => _newChat(context),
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
                    // Its own messenger, or snackbars would show under both panes.
                    : ScaffoldMessenger(
                        child: open.isInvite
                            ? InviteView(
                                key: ValueKey('invite-${open.id}'),
                                client: client,
                                room: open,
                                onAnswered: (accepted) => setState(() {
                                  // Accepted: it turns into a normal chat here.
                                  if (!accepted) _openId = null;
                                }),
                              )
                            : ChatView(
                                key: ValueKey(open.id),
                                client: client,
                                room: open,
                                onOpenRoom: _openRoom,
                                onLeft: _left,
                              ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _push(BuildContext context, ChatListEntry room) {
    if (room.isInvite) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (ctx) => InviteView(
            client: client,
            room: room,
            showBack: true,
            onAnswered: (accepted) {
              Navigator.of(ctx).pop();
              if (accepted) setState(() => _pendingOpen = room.id);
            },
          ),
        ),
      );
      return;
    }
    setState(() => _pushedId = room.id);
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => ChatScreen(
              client: client,
              room: room,
              onOpenRoom: _openRoom,
              onLeft: _left,
            ),
          ),
        )
        .whenComplete(() {
          if (mounted && _pushedId == room.id) {
            setState(() => _pushedId = null);
          }
        });
  }

  /// Opens [roomId] from a screen on top (a profile, chat info): back to the
  /// list first, then the chat once it's listed.
  void _openRoom(String roomId) {
    Navigator.of(context).popUntil((r) => r.isFirst);
    setState(() => _pendingOpen = roomId);
  }

  /// The open chat was left: back to the list.
  void _left() {
    Navigator.of(context).popUntil((r) => r.isFirst);
    setState(() => _openId = null);
  }

  Future<void> _newChat(BuildContext context) async {
    final roomId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => NewChatScreen(client: client)),
    );
    if (roomId != null && mounted) setState(() => _pendingOpen = roomId);
  }

  void _openPendingWhenListed(
    BuildContext context,
    List<ChatListEntry>? rooms, {
    required bool wide,
  }) {
    final pending = _pendingOpen;
    if (pending == null || rooms == null) return;
    final room = rooms
        .where((r) => r.id == pending && (_pendingMayInvite || !r.isInvite))
        .firstOrNull;
    if (room == null) return;
    _pendingOpen = null;
    _pendingMayInvite = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (wide) {
        setState(() => _openId = room.id);
      } else {
        _push(context, room);
      }
    });
  }
}

class _ChatList extends StatelessWidget {
  const _ChatList({
    required this.session,
    required this.client,
    required this.rooms,
    required this.error,
    required this.selectedId,
    required this.search,
    required this.searchFocus,
    required this.onOpen,
    required this.onNewChat,
  });

  final VoidCallback onNewChat;

  final TextEditingController search;
  final FocusNode searchFocus;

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
              const PopupMenuItem(
                value: 'security',
                child: Text('This device'),
              ),
              const PopupMenuItem(value: 'logout', child: Text('Sign out')),
            ],
            onSelected: (v) {
              if (v == 'security') openSecurity(context, session);
              if (v == 'logout') session.logout();
            },
          ),
        ],
        // In the app bar, not the body: it then takes on the app bar's
        // scrolled-under colour instead of standing out as a separate band.
        bottom: rooms == null || rooms.isEmpty
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(_SearchField.height),
                child: ListenableBuilder(
                  listenable: search,
                  builder: (context, _) => _SearchField(
                    controller: search,
                    focus: searchFocus,
                    // Filter again: Enter can arrive before the list redraws.
                    onSubmit: () {
                      final now = filterChats(rooms, search.text);
                      if (now.isNotEmpty) onOpen(now.first);
                    },
                  ),
                ),
              ),
      ),
      body: ListenableBuilder(
        listenable: search,
        builder: (context, _) {
          final query = search.text;
          final shown = rooms == null ? null : filterChats(rooms, query);
          return Column(
            children: [
              if (session.security case final security?)
                _SecurityBanner(session: session, security: security),
              Expanded(
                child: switch ((error, rooms, shown)) {
                  (final Object e, _, _) => Center(
                    child: Text('Could not load chats: $e'),
                  ),
                  (_, null, _) => const Center(
                    child: CircularProgressIndicator(),
                  ),
                  (_, final List<ChatListEntry> r, _) when r.isEmpty =>
                    const _EmptyState(),
                  (_, _, final List<ChatListEntry> s) when s.isEmpty =>
                    _NoMatches(query: query.trim()),
                  (_, _, final List<ChatListEntry> s) => ListView.builder(
                    itemCount: s.length,
                    itemBuilder: (context, i) => _ChatTile(
                      room: s[i],
                      selected: s[i].id == selectedId,
                      onTap: () => onOpen(s[i]),
                    ),
                  ),
                  _ => const SizedBox.shrink(),
                },
              ),
            ],
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: onNewChat,
        tooltip: 'New chat',
        child: const Icon(Icons.edit_outlined),
      ),
    );
  }
}

/// Chats whose name matches [query] (case- and accent-insensitive), in list order.
/// Matches at the start of a word come first.
List<ChatListEntry> filterChats(List<ChatListEntry> rooms, String query) {
  final q = foldForSearch(query.trim());
  if (q.isEmpty) return rooms;
  final starts = <ChatListEntry>[], contains = <ChatListEntry>[];
  for (final r in rooms) {
    final name = foldForSearch(r.name);
    if (name.startsWith(q) || name.contains(' $q')) {
      starts.add(r);
    } else if (name.contains(q)) {
      contains.add(r);
    }
  }
  return [...starts, ...contains];
}

/// Lower case without common accents, so "jose" finds "José".
String foldForSearch(String s) {
  const from = 'àáâãäåāçćčèéêëēěìíîïīñńòóôõöøōùúûüūýÿžźżšśłß';
  const to = 'aaaaaaaccceeeeeeiiiiinnoooooooouuuuuyyzzzsslß';
  final lower = s.toLowerCase();
  final out = StringBuffer();
  for (final ch in lower.split('')) {
    final i = from.indexOf(ch);
    out.write(i >= 0 ? to[i] : ch);
  }
  return out.toString().replaceAll('ß', 'ss');
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focus,
    required this.onSubmit,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final VoidCallback onSubmit;

  /// Dense field (48) plus the bottom padding.
  static const height = 56.0;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () {
            controller.clear();
            focus.unfocus();
          },
        },
        child: TextField(
          key: const ValueKey('chat-search'),
          controller: controller,
          focusNode: focus,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => onSubmit(),
          decoration: InputDecoration(
            hintText: 'Search chats',
            prefixIcon: const Icon(Icons.search),
            isDense: true,
            suffixIcon: controller.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.close),
                    onPressed: controller.clear,
                  ),
          ),
        ),
      ),
    );
  }
}

class _NoMatches extends StatelessWidget {
  const _NoMatches({required this.query});
  final String query;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'No chats match “$query”.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Opens "Confirm it's you" and reports the outcome.
Future<void> openConfirmIdentity(
  BuildContext context,
  SessionController session,
) async {
  final client = session.client, security = session.security;
  if (client == null || security == null) return;
  final messenger = ScaffoldMessenger.of(context);
  final done = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => ConfirmIdentityScreen(client: client, security: security),
    ),
  );
  if (done == true) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'This device is confirmed. Older messages will unlock shortly.',
        ),
      ),
    );
  }
}

/// Enter the recovery key to finish a confirmed device's setup.
Future<void> openRecoveryKey(
  BuildContext context,
  SessionController session,
) async {
  final client = session.client;
  if (client == null) return;
  final messenger = ScaffoldMessenger.of(context);
  final done = await Navigator.of(context).push<bool>(
    MaterialPageRoute(builder: (_) => RecoveryKeyScreen(client: client)),
  );
  if (done == true) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Your message backup is set up on this device.'),
      ),
    );
  }
}

/// The "This device" menu entry: confirm, set up recovery, or say all is well.
Future<void> openSecurity(
  BuildContext context,
  SessionController session,
) async {
  final client = session.client, security = session.security;
  if (client == null || security == null) return;
  if (security.needsConfirmation) return openConfirmIdentity(context, session);
  if (security.needsRecoveryKey) return openRecoveryKey(context, session);
  if (security.canSetUpRecovery) {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => SetUpRecoveryScreen(client: client)),
    );
    return;
  }
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text(
        'This device is confirmed and your messages are backed up.',
      ),
    ),
  );
}

class _SecurityBanner extends StatelessWidget {
  const _SecurityBanner({required this.session, required this.security});
  final SessionController session;
  final SecurityController security;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: security,
      builder: (context, _) {
        if (security.bannerDismissed) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final (icon, text, action, onTap) = security.needsConfirmation
            ? (
                Icons.lock_outline,
                'Confirm it’s you to read your older messages.',
                'Confirm',
                () => openConfirmIdentity(context, session),
              )
            : security.needsRecoveryKey
            ? (
                Icons.key_outlined,
                'Enter your recovery key to finish setting up message backup.',
                'Enter key',
                () => openRecoveryKey(context, session),
              )
            : security.canSetUpRecovery
            ? (
                Icons.shield_outlined,
                'Set up recovery so you never lose your messages.',
                'Set up',
                () => openSecurity(context, session),
              )
            : (null, null, null, null);
        if (icon == null) return const SizedBox.shrink();
        return Material(
          color: scheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
            child: Row(
              children: [
                Icon(icon, size: 20, color: scheme.onSecondaryContainer),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    text!,
                    style: TextStyle(color: scheme.onSecondaryContainer),
                  ),
                ),
                TextButton(onPressed: onTap, child: Text(action!)),
                IconButton(
                  tooltip: 'Dismiss',
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: security.dismissBanner,
                ),
              ],
            ),
          ),
        );
      },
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
