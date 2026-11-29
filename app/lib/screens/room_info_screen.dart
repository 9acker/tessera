import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/directory.dart';
import '../src/rust/api/members.dart';
import '../widgets/avatar.dart';
import 'new_chat_screen.dart' show PeopleSearch, friendlyError, showError;
import 'profile_screen.dart';

/// Above this many members the list gets a filter field.
const _filterFrom = 12;

/// A chat's details: name, topic, notifications, members, inviting, leaving.
class RoomInfoScreen extends StatefulWidget {
  const RoomInfoScreen({
    super.key,
    required this.client,
    required this.roomId,
    this.onOpenRoom,
    this.onLeft,
  });

  final TesseraClient client;
  final String roomId;

  /// Opens another chat (a direct chat started from a member's profile).
  final void Function(String roomId)? onOpenRoom;

  /// The user left this chat.
  final VoidCallback? onLeft;

  @override
  State<RoomInfoScreen> createState() => _RoomInfoScreenState();
}

class _RoomInfoScreenState extends State<RoomInfoScreen> {
  RoomDetails? _details;
  List<Member>? _members;
  Object? _error;
  bool _busy = false;
  String _filter = '';

  TesseraClient get _client => widget.client;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final details = await _client.roomDetails(roomId: widget.roomId);
      if (mounted) setState(() => _details = details);
      final members = await _client.roomMembers(roomId: widget.roomId);
      if (mounted) setState(() => _members = members);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(RoomDetails d) async {
    final name = TextEditingController(text: d.name);
    final topic = TextEditingController(text: d.topic ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit chat'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('room-name'),
              controller: name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('room-topic'),
              controller: topic,
              minLines: 1,
              maxLines: 4,
              decoration: const InputDecoration(labelText: 'Topic'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    final newName = name.text.trim(), newTopic = topic.text.trim();
    name.dispose();
    topic.dispose();
    if (ok != true) return;
    await _run(() async {
      if (newName.isNotEmpty && newName != d.name) {
        await _client.setRoomName(roomId: d.id, name: newName);
      }
      if (newTopic != (d.topic ?? '')) {
        await _client.setRoomTopic(roomId: d.id, topic: newTopic);
      }
    });
  }

  Future<void> _leave(RoomDetails d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(d.isDirect ? 'Leave this chat?' : 'Leave ${d.name}?'),
        content: const Text(
          'You won\'t get new messages from it. To come back, you need a new invitation unless the chat is public.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Leave'),
          ),
        ],
      ),
    );
    if (ok != true || _busy) return;
    setState(() => _busy = true);
    try {
      await _client.leaveRoom(roomId: d.id);
      if (!mounted) return;
      final left = widget.onLeft;
      left == null ? Navigator.of(context).pop() : left();
    } catch (e) {
      if (mounted) {
        showError(context, e);
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openMember(Member m) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProfileScreen(
          client: _client,
          userId: m.userId,
          roomId: widget.roomId,
          onOpenRoom: widget.onOpenRoom,
        ),
      ),
    );
    // Removed, banned or changed: show it.
    if (mounted) _load();
  }

  Future<void> _invite() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _InviteScreen(
          client: _client,
          roomId: widget.roomId,
          members: {for (final m in _members ?? <Member>[]) m.userId},
        ),
      ),
    );
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = _details;
    return Scaffold(
      appBar: AppBar(
        title: Text(d?.isDirect == true ? 'Chat info' : 'Group info'),
        actions: [
          if (d != null && d.canEdit)
            IconButton(
              tooltip: 'Edit',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _busy ? null : () => _edit(d),
            ),
        ],
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: _error != null && d == null
          ? Center(
              child: Text(
                'Could not load this chat.\n${friendlyError(_error!)}',
                textAlign: TextAlign.center,
              ),
            )
          : d == null
          ? const Center(child: CircularProgressIndicator())
          : _content(context, d),
    );
  }

  Widget _content(BuildContext context, RoomDetails d) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final members = _members;
    final q = _filter.toLowerCase();
    final shown = members
        ?.where(
          (m) =>
              q.isEmpty ||
              '${m.displayName} ${m.userId}'.toLowerCase().contains(q),
        )
        .toList();
    final joined = members?.where((m) => !m.invited).length;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const SizedBox(height: 8),
        Center(
          child: InitialsAvatar(
            name: d.name,
            seed: d.id,
            size: 96,
            image: d.avatarUrl,
          ),
        ),
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            d.name.isEmpty ? 'Unnamed chat' : d.name,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (d.alias != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              d.alias!,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        if (d.topic != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
            child: Text(d.topic!, textAlign: TextAlign.center),
          ),
        const SizedBox(height: 12),
        if (d.isEncrypted)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.lock_outline,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Messages are end-to-end encrypted',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        const SizedBox(height: 16),
        _Section('Notifications'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<NotificationMode>(
            segments: const [
              ButtonSegment(
                value: NotificationMode.all,
                label: Text('All'),
                icon: Icon(Icons.notifications_outlined),
              ),
              ButtonSegment(
                value: NotificationMode.mentionsOnly,
                label: Text('Mentions'),
                icon: Icon(Icons.alternate_email),
              ),
              ButtonSegment(
                value: NotificationMode.mute,
                label: Text('Off'),
                icon: Icon(Icons.notifications_off_outlined),
              ),
            ],
            selected: {d.notifications},
            showSelectedIcon: false,
            onSelectionChanged: _busy
                ? null
                : (s) => _run(
                    () => _client.setNotificationMode(
                      roomId: d.id,
                      mode: s.single,
                    ),
                  ),
          ),
        ),
        const SizedBox(height: 12),
        _Section(
          joined == null
              ? 'Members'
              : '$joined ${joined == 1 ? 'member' : 'members'}',
        ),
        if (d.canInvite)
          ListTile(
            leading: const CircleAvatar(
              child: Icon(Icons.person_add_alt_1_outlined),
            ),
            title: const Text('Invite people'),
            onTap: _busy ? null : _invite,
          ),
        if ((members?.length ?? 0) > _filterFrom)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: TextField(
              decoration: const InputDecoration(
                hintText: 'Find a member',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _filter = v.trim()),
            ),
          ),
        if (shown == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        else
          for (final m in shown) _MemberTile(m, onTap: () => _openMember(m)),
        const Divider(height: 24),
        ListTile(
          leading: Icon(Icons.logout, color: scheme.error),
          title: Text(
            d.isDirect ? 'Leave chat' : 'Leave group',
            style: TextStyle(color: scheme.error),
          ),
          onTap: _busy ? null : () => _leave(d),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  const _MemberTile(this.member, {required this.onTap});
  final Member member;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final m = member;
    final theme = Theme.of(context);
    final role = roleLabel(m.role);
    return ListTile(
      leading: InitialsAvatar(
        name: m.displayName ?? m.userId,
        seed: m.userId,
        size: 40,
        image: m.avatarUrl,
      ),
      title: Text(
        m.displayName ?? m.userId,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        m.invited ? 'Invited' : m.userId,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: role == null
          ? null
          : Text(
              role,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
      onTap: onTap,
    );
  }
}

/// Finds people and invites them one tap at a time.
class _InviteScreen extends StatefulWidget {
  const _InviteScreen({
    required this.client,
    required this.roomId,
    required this.members,
  });
  final TesseraClient client;
  final String roomId;

  /// Already in the chat (or invited).
  final Set<String> members;

  @override
  State<_InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends State<_InviteScreen> {
  final _invited = <String>{};
  String? _pending;

  Future<void> _invite(Person p) async {
    if (_pending != null || _done(p)) return;
    setState(() => _pending = p.userId);
    try {
      await widget.client.invite(roomId: widget.roomId, userId: p.userId);
      if (mounted) setState(() => _invited.add(p.userId));
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  bool _done(Person p) =>
      _invited.contains(p.userId) || widget.members.contains(p.userId);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Invite people')),
      body: ListView(
        children: [
          PeopleSearch(
            client: widget.client,
            onPick: _invite,
            trailing: (p) => _pending == p.userId
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : _done(p)
                ? const Icon(Icons.check)
                : const Icon(Icons.person_add_alt_1_outlined),
          ),
        ],
      ),
    );
  }
}
