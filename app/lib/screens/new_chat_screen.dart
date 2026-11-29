import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/directory.dart';
import '../widgets/avatar.dart';

/// Rust errors carry a user-worded first line.
String friendlyError(Object e) {
  final text = '$e'.replaceFirst(RegExp(r'^AnyhowException\('), '');
  return text.split('\n').first.replaceFirst(RegExp(r'\)$'), '');
}

void showError(BuildContext context, Object e) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(friendlyError(e))));

/// Searches people as you type (debounced), for new chats and groups.
class PeopleSearch extends StatefulWidget {
  const PeopleSearch({
    super.key,
    required this.client,
    required this.onPick,
    this.trailing,
    this.autofocus = true,
  });
  final TesseraClient client;
  final void Function(Person) onPick;
  final Widget Function(Person)? trailing;
  final bool autofocus;

  @override
  State<PeopleSearch> createState() => _PeopleSearchState();
}

class _PeopleSearchState extends State<PeopleSearch> {
  final _query = TextEditingController();
  Timer? _debounce;
  List<Person> _results = const [];
  bool _searching = false;
  String? _error;
  int _generation = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _changed(String q) {
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() {
        _results = const [];
        _error = null;
        _searching = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(q));
  }

  Future<void> _search(String q) async {
    final gen = ++_generation;
    setState(() => _searching = true);
    try {
      final found = await widget.client.searchPeople(query: q);
      if (!mounted || gen != _generation) return;
      setState(() {
        _results = found;
        _error = null;
      });
    } catch (e) {
      if (mounted && gen == _generation) {
        setState(() => _error = friendlyError(e));
      }
    } finally {
      if (mounted && gen == _generation) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final q = _query.text.trim();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            key: const ValueKey('people-search'),
            controller: _query,
            autofocus: widget.autofocus,
            autocorrect: false,
            decoration: InputDecoration(
              hintText: 'Name or @user:server',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searching
                  ? const Padding(
                      padding: EdgeInsets.all(14),
                      child: SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : null,
            ),
            onChanged: _changed,
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              _error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        if (_error == null && !_searching && q.isNotEmpty && _results.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'No one found. Try their full Matrix ID, like @alice:example.org.',
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        for (final p in _results)
          ListTile(
            leading: InitialsAvatar(
              name: p.displayName ?? p.userId,
              seed: p.userId,
              size: 40,
              image: p.avatarUrl,
            ),
            title: Text(
              p.displayName ?? p.userId,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: p.displayName == null
                ? null
                : Text(p.userId, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: widget.trailing?.call(p),
            onTap: () => widget.onPick(p),
          ),
      ],
    );
  }
}

/// "New chat": find a person; plus new group and joining a room.
/// Pops with the room ID to open.
class NewChatScreen extends StatefulWidget {
  const NewChatScreen({super.key, required this.client});
  final TesseraClient client;

  @override
  State<NewChatScreen> createState() => _NewChatScreenState();
}

class _NewChatScreenState extends State<NewChatScreen> {
  bool _busy = false;

  Future<void> _open(Person p) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final roomId = await widget.client.openDirectChat(userId: p.userId);
      if (mounted) Navigator.of(context).pop(roomId);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _push(Widget screen) async {
    final roomId = await Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => screen));
    if (roomId != null && mounted) Navigator.of(context).pop(roomId);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New chat')),
      body: ListView(
        children: [
          if (_busy) const LinearProgressIndicator(),
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.group_add_outlined)),
            title: const Text('New group'),
            onTap: () => _push(NewGroupScreen(client: widget.client)),
          ),
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.tag)),
            title: const Text('Join a room'),
            subtitle: const Text('By address or link'),
            onTap: () => _push(JoinRoomScreen(client: widget.client)),
          ),
          const Divider(),
          PeopleSearch(client: widget.client, onPick: _open),
        ],
      ),
    );
  }
}

/// Name, topic and people for a new private group. Pops with its room ID.
class NewGroupScreen extends StatefulWidget {
  const NewGroupScreen({super.key, required this.client});
  final TesseraClient client;

  @override
  State<NewGroupScreen> createState() => _NewGroupScreenState();
}

class _NewGroupScreenState extends State<NewGroupScreen> {
  final _name = TextEditingController();
  final _topic = TextEditingController();
  final _people = <Person>[];
  bool _encrypted = true;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _topic.dispose();
    super.dispose();
  }

  void _toggle(Person p) => setState(() {
    final i = _people.indexWhere((x) => x.userId == p.userId);
    i >= 0 ? _people.removeAt(i) : _people.add(p);
  });

  Future<void> _create() async {
    if (_busy || _name.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final roomId = await widget.client.createGroup(
        name: _name.text,
        topic: _topic.text.trim().isEmpty ? null : _topic.text,
        people: [for (final p in _people) p.userId],
        encrypted: _encrypted,
      );
      if (mounted) Navigator.of(context).pop(roomId);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canCreate = _name.text.trim().isNotEmpty && !_busy;
    return Scaffold(
      appBar: AppBar(
        title: const Text('New group'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
              onPressed: canCreate ? _create : null,
              child: const Text('Create'),
            ),
          ),
        ],
      ),
      body: ListView(
        children: [
          if (_busy) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: TextField(
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Group name'),
              onChanged: (_) => setState(() {}),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              controller: _topic,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Topic (optional)'),
            ),
          ),
          SwitchListTile(
            value: _encrypted,
            onChanged: (v) => setState(() => _encrypted = v),
            title: const Text('End-to-end encrypted'),
            subtitle: const Text('Can’t be turned off later'),
          ),
          if (_people.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final p in _people)
                    InputChip(
                      avatar: InitialsAvatar(
                        name: p.displayName ?? p.userId,
                        seed: p.userId,
                        size: 24,
                        image: p.avatarUrl,
                      ),
                      label: Text(p.displayName ?? p.userId),
                      onDeleted: () => _toggle(p),
                    ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              'Add people',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          PeopleSearch(
            client: widget.client,
            autofocus: false,
            onPick: _toggle,
            trailing: (p) => Icon(
              _people.any((x) => x.userId == p.userId)
                  ? Icons.check_circle
                  : Icons.add_circle_outline,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Join by address or link. Pops with the room ID.
class JoinRoomScreen extends StatefulWidget {
  const JoinRoomScreen({super.key, required this.client});
  final TesseraClient client;

  @override
  State<JoinRoomScreen> createState() => _JoinRoomScreenState();
}

class _JoinRoomScreenState extends State<JoinRoomScreen> {
  final _address = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    if (_busy || _address.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final roomId = await widget.client.joinRoom(address: _address.text);
      if (mounted) Navigator.of(context).pop(roomId);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Join a room')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _address,
              autofocus: true,
              autocorrect: false,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'Room address or link',
                hintText: '#room:example.org',
                errorText: _error,
              ),
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _join(),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy || _address.text.trim().isEmpty ? null : _join,
              child: _busy
                  ? const SizedBox.square(
                      dimension: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  : const Text('Join'),
            ),
          ],
        ),
      ),
    );
  }
}

/// An invitation: who sent it, Accept / Decline. [onAnswered] gets `true` when
/// accepted.
class InviteView extends StatefulWidget {
  const InviteView({
    super.key,
    required this.client,
    required this.room,
    required this.onAnswered,
    this.showBack = false,
  });
  final TesseraClient client;
  final ChatListEntry room;
  final void Function(bool accepted) onAnswered;
  final bool showBack;

  @override
  State<InviteView> createState() => _InviteViewState();
}

class _InviteViewState extends State<InviteView> {
  InviteInfo? _info;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.client
        .inviteInfo(roomId: widget.room.id)
        .then(
          (i) => mounted ? setState(() => _info = i) : null,
          onError: (Object _) {},
        );
  }

  Future<void> _answer(bool accept) async {
    setState(() => _busy = true);
    try {
      accept
          ? await widget.client.acceptInvite(roomId: widget.room.id)
          : await widget.client.declineInvite(roomId: widget.room.id);
      widget.onAnswered(accept);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final room = widget.room;
    final info = _info;
    final inviter = info == null ? null : (info.inviterName ?? info.inviterId);
    final name = room.name.isEmpty ? 'a chat' : room.name;
    return Scaffold(
      appBar: AppBar(automaticallyImplyLeading: widget.showBack),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: InitialsAvatar(
                    name: room.name,
                    seed: room.id,
                    size: 72,
                    image: room.avatarUrl,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  name,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  inviter == null
                      ? 'You’re invited.'
                      : (info!.isDirect
                            ? '$inviter wants to chat with you.'
                            : '$inviter invited you.'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 28),
                FilledButton(
                  onPressed: _busy ? null : () => _answer(true),
                  child: const Text('Accept'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                  onPressed: _busy ? null : () => _answer(false),
                  child: const Text('Decline'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
