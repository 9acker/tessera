import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../perf.dart';
import '../src/rust/api/client.dart';
import '../state/accounts.dart';
import '../state/chat_list_changes.dart';
import '../state/security.dart';
import '../state/share.dart';
import '../state/session.dart';
import '../widgets/account_switcher.dart';
import '../widgets/avatar.dart';
import '../widgets/spaces.dart';
import '../widgets/time_format.dart';
import 'chat_view.dart';
import 'new_chat_screen.dart';
import 'security_screens.dart';
import 'settings_screen.dart';
import 'share_screen.dart';

/// Wide windows show the chat list and the open chat side by side.
const twoPaneMinWidth = 720.0;

/// The logged-in home: chat list, plus the open chat on wide screens.
class ChatListScreen extends StatefulWidget {
  const ChatListScreen({super.key, required this.session, this.accounts});

  final SessionController session;

  /// All accounts, for the switcher in the app bar's corner (`null`: tests
  /// of the screen alone).
  final Accounts? accounts;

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

  /// Showing the low-priority chats instead of the main list.
  bool _lowPriorityOpen = false;

  /// Changes made from the list, shown before the server confirms them.
  final _changes = ChatListChanges();

  /// A share from another app, for the chat the user chose.
  ShareRequest? _share;

  /// The chats as last listed: where messages can be forwarded to.
  List<ChatListEntry> _lastRooms = const [];
  List<ChatListEntry> _chats() => _lastRooms;

  /// The chat picker for a share is open.
  bool _choosingShareTarget = false;

  /// The joined spaces, each top-level one followed by its sub-spaces.
  List<SpaceEntry> _spaces = const [];
  StreamSubscription<List<SpaceEntry>>? _spacesSub;

  /// The space the list is narrowed to; `null` = all chats. Not kept across
  /// restarts: the app always opens on all chats.
  String? _spaceId;

  SpaceEntry? get _space => _spaces.where((s) => s.id == _spaceId).firstOrNull;

  /// What the chosen space holds, joined or not (`null` while loading).
  List<SpaceChildEntry>? _spaceChildren;
  Object? _spaceChildrenError;

  /// Rooms being joined from the space, and ones joined but not listed yet.
  final _joining = <String>{};
  final _joinedHere = <String>{};

  /// Shows [id]'s chats (`null` = all chats) and loads what else it holds.
  /// Call inside `setState`.
  void _selectSpace(String? id) {
    _lowPriorityOpen = false;
    if (id == _spaceId) return;
    _spaceId = id;
    _spaceChildren = null;
    _spaceChildrenError = null;
    if (id != null) _loadSpaceChildren(id);
  }

  Future<void> _loadSpaceChildren(String id) async {
    try {
      final children = await client.spaceChildren(spaceId: id);
      if (!mounted || _spaceId != id) return;
      setState(() => _spaceChildren = children);
    } catch (e) {
      debugPrint('space children: $e');
      if (!mounted || _spaceId != id) return;
      setState(() => _spaceChildrenError = e);
    }
  }

  /// Joins a room found in the chosen space; a room opens once it's listed.
  Future<void> _joinFromSpace(SpaceChildEntry child) async {
    setState(() => _joining.add(child.id));
    final messenger = ScaffoldMessenger.of(context);
    try {
      final id = await client.joinSpaceChild(roomId: child.id, via: child.via);
      if (!mounted) return;
      setState(() {
        _joinedHere.add(id);
        if (!child.isSpace) _pendingOpen = id;
      });
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Could not join “${child.name}”. $e')),
      );
    } finally {
      if (mounted) setState(() => _joining.remove(child.id));
    }
  }

  /// Back to all chats when [roomId] isn't in the chosen space, so a chat
  /// opened from elsewhere is in the list.
  void _showAllUnlessIn(String roomId) {
    final space = _space;
    if (space != null && !space.roomIds.contains(roomId)) _selectSpace(null);
  }

  @override
  void initState() {
    super.initState();
    widget.session.security?.addListener(_offerConfirmation);
    widget.session.notifications?.openRequests.addListener(
      _openFromNotification,
    );
    SharedFiles.pending.addListener(_onShared);
    widget.session.settings?.addListener(_onSettings);
    _spacesSub = client.watchSpaces().listen((spaces) {
      if (mounted) setState(() => _spaces = spaces);
    }, onError: (Object e) => debugPrint('spaces: $e'));
    // Switched here by a click on one of this account's notifications.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openFromNotification();
    });
  }

  void _onSettings() {
    if (mounted) setState(() {});
  }

  /// Something was shared from another app: choose a chat once the list is there.
  void _onShared() => setState(() {});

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
      _showAllUnlessIn(room);
      _pendingOpen = room;
      _pendingMayInvite = true;
    });
  }

  @override
  void dispose() {
    widget.session.security?.removeListener(_offerConfirmation);
    widget.session.notifications
      ?..openRequests.removeListener(_openFromNotification)
      ..visibleRoom = null;
    SharedFiles.pending.removeListener(_onShared);
    widget.session.settings?.removeListener(_onSettings);
    _spacesSub?.cancel();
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
          final rooms = switch (snap.data) {
            final rooms? => _changes.apply(rooms),
            null => null,
          };
          if (rooms != null) _lastRooms = rooms;
          _openPendingWhenListed(context, rooms, wide: wide);
          if (rooms != null &&
              SharedFiles.pending.value != null &&
              !_choosingShareTarget &&
              // Not the account being switched away from.
              (widget.accounts?.active ?? widget.session) == widget.session) {
            _choosingShareTarget = true;
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _chooseShareTarget(rooms, wide: wide),
            );
          }
          widget.session.notifications?.visibleRoom = wide
              ? _openId
              : _pushedId;
          final space = _space;
          final byId = {
            for (final r in rooms ?? const <ChatListEntry>[]) r.id: r,
          };
          final settings = widget.session.settings;
          final railOpen =
              wide && _spaces.isNotEmpty && (settings?.spaceRail ?? true);
          final list = _ChatList(
            session: widget.session,
            accountButton: switch (widget.accounts) {
              final accounts? => AccountButton(accounts: accounts),
              null => null,
            },
            client: client,
            rooms: rooms == null ? null : chatsIn(space, rooms),
            spaceName: space?.name,
            onPickSpace: _spaces.isEmpty || railOpen
                ? null
                : (anchor) => _pickSpace(anchor, byId, wide: wide),
            onAllChats: space == null
                ? null
                : () => setState(() => _selectSpace(null)),
            // What the space holds beyond the chats the user is in (joined
            // sub-spaces have their own place among the spaces).
            spaceMore: space == null
                ? null
                : _spaceChildrenError != null
                ? const SpaceMore.failed()
                : switch (_spaceChildren) {
                    null => const SpaceMore.loading(),
                    final children => SpaceMore([
                      for (final c in children)
                        if (!c.joined &&
                            !byId.containsKey(c.id) &&
                            !_joinedHere.contains(c.id) &&
                            !_spaces.any((s) => s.id == c.id))
                          c,
                    ]),
                  },
            joining: _joining,
            onJoin: _joinFromSpace,
            onRetrySpace: () => setState(() {
              final id = _spaceId;
              _spaceChildrenError = null;
              if (id != null) _loadSpaceChildren(id);
            }),
            error: snap.error,
            selectedId: wide ? _openId : null,
            search: _search,
            searchFocus: _searchFocus,
            onOpen: (room) =>
                wide ? setState(() => _openId = room.id) : _push(context, room),
            onNewChat: () => _newChat(context),
            lowPriorityOpen: _lowPriorityOpen,
            onLowPriorityOpen: (open) =>
                setState(() => _lowPriorityOpen = open),
            onAction: _apply,
          );
          if (!wide) return list;

          final open = rooms?.where((r) => r.id == _openId).firstOrNull;
          final listWidth = (constraints.maxWidth * 0.32).clamp(300.0, 400.0);
          return Row(
            children: [
              if (railOpen)
                SpaceRail(
                  spaces: _spaces,
                  rooms: byId,
                  selected: space?.id,
                  onSelect: (id) => setState(() => _selectSpace(id)),
                  onHide: () => settings?.spaceRail = false,
                ),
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
                                  // Accepted: it turns into a normal chat
                                  // here; a space instead shows its chats.
                                  if (!accepted || open.isSpace) _openId = null;
                                  if (accepted && open.isSpace) {
                                    _selectSpace(open.id);
                                  }
                                }),
                              )
                            : ChatView(
                                key: ValueKey(open.id),
                                client: client,
                                room: open,
                                onOpenRoom: _openRoom,
                                onLeft: _left,
                                shared: _share,
                                chats: _chats,
                              ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Asks which space to show (the title's ▾).
  Future<void> _pickSpace(
    BuildContext anchor,
    Map<String, ChatListEntry> rooms, {
    required bool wide,
  }) async {
    final choice = await pickSpace(
      anchor,
      spaces: _spaces,
      rooms: rooms,
      selected: _space?.id,
      wide: wide,
    );
    if (!mounted) return;
    switch (choice) {
      case ChoseSpace(:final id):
        setState(() => _selectSpace(id));
      case ShowSpaceRail():
        widget.session.settings?.spaceRail = true;
      case null:
    }
  }

  /// Runs a chat-list action, showing its result right away.
  Future<void> _apply(ChatListEntry room, RoomAction action) async {
    final id = room.id;
    final Future<void> request;
    switch (action) {
      case RoomAction.markRead:
        _changes.markRead(id);
        request = client.markRoomRead(roomId: id);
      case RoomAction.markUnread:
        _changes.markUnread(id);
        request = client.markRoomUnread(roomId: id);
      case RoomAction.pin || RoomAction.unpin:
        final pin = action == RoomAction.pin;
        _changes.setFavourite(id, pin);
        request = client.setRoomFavourite(roomId: id, favourite: pin);
      case RoomAction.lowPriority || RoomAction.notLowPriority:
        final low = action == RoomAction.lowPriority;
        _changes.setLowPriority(id, low);
        request = client.setRoomLowPriority(roomId: id, lowPriority: low);
    }
    setState(() {});
    final messenger = ScaffoldMessenger.of(context);
    if (action == RoomAction.lowPriority) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('“${room.name}” moved to Low priority'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => _apply(room, RoomAction.notLowPriority),
          ),
        ),
      );
    }
    try {
      await request;
    } catch (e) {
      debugPrint('chat action $action failed: $e');
      if (!mounted) return;
      setState(() => _changes.forget(id));
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not change “${room.name}”. $e')),
        );
    }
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
              if (!accepted) return;
              setState(() {
                // A space isn't opened like a chat: show its chats instead.
                if (room.isSpace) {
                  _selectSpace(room.id);
                } else {
                  _pendingOpen = room.id;
                }
              });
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
              shared: _share,
              chats: _chats,
            ),
          ),
        )
        .whenComplete(() {
          if (mounted && _pushedId == room.id) {
            setState(() => _pushedId = null);
          }
        });
  }

  /// Asks which chat a share goes to, then opens it; the chat's composer
  /// shows the files for confirming (with a caption) and sends them, or
  /// holds the shared text.
  Future<void> _chooseShareTarget(
    List<ChatListEntry> rooms, {
    required bool wide,
  }) async {
    if (!mounted) return;
    final shared = SharedFiles.take();
    if (shared == null) {
      _choosingShareTarget = false;
      return;
    }
    final navigator = Navigator.of(context);
    navigator.popUntil((r) => r.isFirst);
    final room = await navigator.push<ChatListEntry>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ShareTargetScreen(
          rooms: [
            for (final r in rooms)
              if (!r.isInvite) r,
          ],
          shared: shared,
          account: _shareAccount(shared),
        ),
      ),
    );
    _choosingShareTarget = false;
    if (room == null || !mounted) {
      // Shared again meanwhile: ask for that one.
      if (mounted) setState(() {});
      return;
    }
    setState(() => _share = ShareRequest(room.id, shared));
    if (wide) {
      setState(() => _openId = room.id);
    } else {
      _push(context, room);
    }
    if (SharedFiles.pending.value != null) setState(() {});
  }

  /// With several accounts, sharing can move to another one: its chat list
  /// then asks for the chat again.
  Widget? _shareAccount(Shared shared) {
    final accounts = widget.accounts;
    if (accounts == null || accounts.all.length < 2) return null;
    return AccountPickerButton(
      accounts: accounts,
      onPick: (other) {
        if (other == widget.session) return;
        SharedFiles.pending.value = shared;
        accounts.activate(other);
      },
    );
  }

  /// Opens [roomId] from a screen on top (a profile, chat info): back to the
  /// list first, then the chat once it's listed.
  void _openRoom(String roomId) {
    Navigator.of(context).popUntil((r) => r.isFirst);
    setState(() {
      _showAllUnlessIn(roomId);
      _pendingOpen = roomId;
    });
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
    if (roomId != null && mounted) {
      setState(() {
        _showAllUnlessIn(roomId);
        _pendingOpen = roomId;
      });
    }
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
    required this.accountButton,
    required this.client,
    required this.rooms,
    required this.spaceName,
    required this.onPickSpace,
    required this.onAllChats,
    required this.spaceMore,
    required this.joining,
    required this.onJoin,
    required this.onRetrySpace,
    required this.error,
    required this.selectedId,
    required this.search,
    required this.searchFocus,
    required this.onOpen,
    required this.onNewChat,
    required this.lowPriorityOpen,
    required this.onLowPriorityOpen,
    required this.onAction,
  });

  final VoidCallback onNewChat;
  final Widget? accountButton;

  /// The space the list is narrowed to (`null` = all chats).
  final String? spaceName;

  /// Opens the space choice under the given title; `null` when there's
  /// nothing to choose or the spaces have their own bar.
  final void Function(BuildContext anchor)? onPickSpace;

  /// Goes back from a space to all chats.
  final VoidCallback? onAllChats;

  /// The rooms of the chosen space the user isn't in (`null`: no space).
  final SpaceMore? spaceMore;
  final Set<String> joining;
  final void Function(SpaceChildEntry room) onJoin;
  final VoidCallback onRetrySpace;

  /// Showing the low-priority chats instead of the main list.
  final bool lowPriorityOpen;
  final void Function(bool open) onLowPriorityOpen;
  final void Function(ChatListEntry room, RoomAction action) onAction;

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
    final rooms = this.rooms?.allGrouped;
    final low = rooms?.lowPriority ?? const [];
    final lowNews = low.where((r) => r.hasNews).toList();
    final scaffold = _scaffold(context, rooms, low, lowNews);
    // Back (button or gesture) first clears a search, then leaves the
    // low-priority view, then a space, before leaving the app.
    return ListenableBuilder(
      listenable: search,
      builder: (context, child) => PopScope(
        canPop: search.text.isEmpty && !lowPriorityOpen && onAllChats == null,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (search.text.isNotEmpty) {
            search.clear();
            searchFocus.unfocus();
          } else if (lowPriorityOpen) {
            onLowPriorityOpen(false);
          } else {
            onAllChats?.call();
          }
        },
        child: child!,
      ),
      child: scaffold,
    );
  }

  Widget _scaffold(
    BuildContext context,
    List<ChatListEntry>? rooms,
    List<ChatListEntry> low,
    List<ChatListEntry> lowNews,
  ) {
    return Scaffold(
      appBar: AppBar(
        leading: lowPriorityOpen
            ? BackButton(onPressed: () => onLowPriorityOpen(false))
            : onAllChats != null && onPickSpace != null
            ? IconButton(
                key: const ValueKey('all-chats'),
                tooltip: 'Show all chats',
                icon: const Icon(Icons.close),
                onPressed: onAllChats,
              )
            : accountButton,
        title: switch ((lowPriorityOpen, onPickSpace)) {
          (true, _) => const Text(
            'Low priority',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          (false, final pick?) => Builder(
            builder: (anchor) => SpaceTitle(
              title: spaceName ?? 'Chats',
              onTap: () => pick(anchor),
            ),
          ),
          _ => Text(
            spaceName ?? 'Chats',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        },
        actions: [
          if (lowPriorityOpen && lowNews.isNotEmpty)
            IconButton(
              key: const ValueKey('mark-all-read'),
              tooltip: 'Mark all as read',
              icon: const Icon(Icons.done_all),
              onPressed: () {
                for (final r in lowNews) {
                  onAction(r, RoomAction.markRead);
                }
              },
            ),
          if (!lowPriorityOpen)
            IconButton(
              key: const ValueKey('settings'),
              tooltip: 'Settings',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SettingsScreen(session: session),
                ),
              ),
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
          final searching = query.trim().isNotEmpty;
          final shown = rooms == null
              ? null
              : searching
              ? filterChats(rooms, query)
              : lowPriorityOpen
              ? low
              : rooms.mainList;
          // The way into the low-priority chats, above the main list.
          final lowRow = !searching && !lowPriorityOpen && low.isNotEmpty;
          // Below the chats: what else the chosen space holds.
          final more = spaceMore;
          final tail = <Widget>[
            if (more != null && !searching && !lowPriorityOpen)
              if (more.loading)
                const SpaceMoreLoading()
              else if (more.failed)
                SpaceMoreFailed(onRetry: onRetrySpace)
              else if (more.rooms.isNotEmpty) ...[
                const SpaceMoreHeader(),
                for (final c in more.rooms)
                  SpaceChildTile(
                    key: ValueKey('space-child-${c.id}'),
                    room: c,
                    joining: joining.contains(c.id),
                    onJoin: () => onJoin(c),
                  ),
              ],
          ];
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
                  (_, final List<ChatListEntry> r, _)
                      when r.isEmpty && tail.isEmpty =>
                    _EmptyState(inSpace: spaceName != null),
                  (_, _, final List<ChatListEntry> s)
                      when s.isEmpty && searching =>
                    _NoMatches(query: query.trim()),
                  (_, _, final List<ChatListEntry> s)
                      when s.isEmpty && lowPriorityOpen =>
                    const _NoLowPriority(),
                  (_, _, final List<ChatListEntry> s) => ListView.builder(
                    itemCount: s.length + (lowRow ? 1 : 0) + tail.length,
                    itemBuilder: (context, i) {
                      final chats = s.length + (lowRow ? 1 : 0);
                      if (i >= chats) return tail[i - chats];
                      if (lowRow && i == 0) {
                        return _LowPriorityRow(
                          rooms: low,
                          onTap: () => onLowPriorityOpen(true),
                        );
                      }
                      final room = s[lowRow ? i - 1 : i];
                      return _ChatTile(
                        key: ValueKey(room.id),
                        room: room,
                        selected: room.id == selectedId,
                        onTap: () => onOpen(room),
                        onAction: (action) => onAction(room, action),
                      );
                    },
                  ),
                  _ => const SizedBox.shrink(),
                },
              ),
            ],
          );
        },
      ),
      floatingActionButton: lowPriorityOpen
          ? null
          : FloatingActionButton(
              // While switching accounts both chat lists are on screen.
              heroTag: ObjectKey(session),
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

/// What a chat's menu in the list (long press, right click) can do.
enum RoomAction {
  markRead('Mark as read', Icons.mark_chat_read_outlined),
  markUnread('Mark as unread', Icons.mark_chat_unread_outlined),
  pin('Pin to top', Icons.push_pin_outlined),
  unpin('Unpin', Icons.push_pin),
  lowPriority('Move to Low priority', Icons.low_priority),
  notLowPriority('Move back to Chats', Icons.move_up);

  const RoomAction(this.label, this.icon);
  final String label;
  final IconData icon;

  /// The actions offered for [room].
  static List<RoomAction> forRoom(ChatListEntry room) => [
    room.hasNews ? markRead : markUnread,
    if (!room.isLowPriority) room.isFavourite ? unpin : pin,
    room.isLowPriority ? notLowPriority : lowPriority,
  ];
}

/// Shows [room]'s actions: a menu at [at] (right click), else a bottom sheet.
Future<RoomAction?> showRoomActions(
  BuildContext context,
  ChatListEntry room, {
  Offset? at,
}) {
  final actions = RoomAction.forRoom(room);
  if (at != null) {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    return showMenu<RoomAction>(
      context: context,
      position: RelativeRect.fromRect(
        at & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final a in actions)
          PopupMenuItem(
            value: a,
            child: Row(
              children: [
                Icon(a.icon, size: 20),
                const SizedBox(width: 12),
                Flexible(child: Text(a.label, overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
      ],
    );
  }
  return showModalBottomSheet<RoomAction>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              room.name.isEmpty ? 'Unnamed chat' : room.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
          ),
          for (final a in actions)
            ListTile(
              leading: Icon(a.icon),
              title: Text(a.label),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              onTap: () => Navigator.of(ctx).pop(a),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({
    super.key,
    required this.room,
    required this.selected,
    required this.onTap,
    required this.onAction,
  });

  final ChatListEntry room;
  final bool selected;
  final VoidCallback onTap;
  final void Function(RoomAction) onAction;

  /// "Alice: see you" in groups, "You: ok" for own messages, plain text in DMs.
  String get _subtitle {
    if (room.isInvite) {
      return room.isSpace ? 'Invitation to a space' : 'Invitation';
    }
    final text = room.lastMessage;
    if (text == null) return room.isDirect ? 'Direct message' : 'Group';
    final sender = room.lastMessageSender;
    if (sender == null) return text;
    if (sender.isEmpty) return 'You: $text';
    return room.isDirect ? text : '$sender: $text';
  }

  Future<void> _menu(BuildContext context, {Offset? at}) async {
    if (room.isInvite) return;
    final action = await showRoomActions(context, room, at: at);
    if (action != null) onAction(action);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final unread = room.hasNews;
    // Low priority chats don't shout: grey counts, unless someone mentions you.
    final quiet = room.isLowPriority && room.unreadMentions == 0;
    final count = room.unreadMessages > 0
        ? (room.unreadMessages > 99 ? '99+' : '${room.unreadMessages}')
        : null;
    return GestureDetector(
      onSecondaryTapUp: (d) => _menu(context, at: d.globalPosition),
      child: ListTile(
        selected: selected,
        selectedTileColor: scheme.primary.withValues(alpha: 0.12),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14),
        visualDensity: const VisualDensity(vertical: -2),
        leading: InitialsAvatar(
          name: room.name,
          seed: room.id,
          size: 44,
          image: room.avatarUrl,
        ),
        title: Text(
          room.name.isEmpty ? 'Unnamed chat' : room.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: unread && !quiet ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        subtitle: Text(
          _subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: unread && !quiet
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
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
                color: unread && !quiet
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (room.callParticipants > 0)
                  const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: Icon(
                      Icons.call,
                      key: ValueKey('in-call'),
                      size: 16,
                      color: Color(0xFF2E7D32),
                    ),
                  ),
                if (unread)
                  Badge(
                    key: const ValueKey('unread-badge'),
                    // Marked unread without new messages: just a dot.
                    label: count == null ? null : Text(count),
                    smallSize: 10,
                    backgroundColor: room.unreadMentions > 0
                        ? scheme.error
                        : quiet
                        ? scheme.outline
                        : scheme.primary,
                  )
                else if (room.isFavourite)
                  Icon(
                    Icons.push_pin,
                    key: const ValueKey('pinned'),
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          ],
        ),
        onTap: onTap,
        onLongPress: () => _menu(context),
      ),
    );
  }
}

/// The entry to the low-priority chats: which have news, without counts.
class _LowPriorityRow extends StatelessWidget {
  const _LowPriorityRow({required this.rooms, required this.onTap});

  final List<ChatListEntry> rooms;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final news = rooms.where((r) => r.hasNews).toList();
    final mentions = rooms.fold(0, (n, r) => n + r.unreadMentions);
    final subtitle = news.isEmpty
        ? (rooms.length == 1 ? '1 chat' : '${rooms.length} chats')
        : news.map((r) => r.name).take(4).join(', ');
    return ListTile(
      key: const ValueKey('low-priority'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: CircleAvatar(
        radius: 24,
        backgroundColor: scheme.surfaceContainerHighest,
        child: Icon(Icons.inventory_2_outlined, color: scheme.onSurfaceVariant),
      ),
      title: const Text(
        'Low priority',
        style: TextStyle(fontWeight: FontWeight.w500),
      ),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: mentions > 0
          ? Badge(
              label: Text(mentions > 99 ? '99+' : '$mentions'),
              backgroundColor: scheme.error,
            )
          : news.isNotEmpty
          ? Badge(smallSize: 10, backgroundColor: scheme.outline)
          : null,
      onTap: onTap,
    );
  }
}

class _NoLowPriority extends StatelessWidget {
  const _NoLowPriority();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Chats you move here stay out of the main list. '
          'Long-press or right-click a chat to move it.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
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
  const _EmptyState({this.inSpace = false});

  /// A space is chosen: its chats aren't joined (yet).
  final bool inSpace;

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
          Text(
            inSpace ? 'No chats from this space yet' : 'No chats yet',
            style: theme.textTheme.titleMedium,
          ),
        ],
      ),
    );
  }
}
